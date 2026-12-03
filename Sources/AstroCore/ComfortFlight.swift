import Foundation
import simd

/// Tour-mode flight tuned against motion sickness.
///
/// Rotation and translation never happen fast at the same time:
/// 1. **Turn** in place: first yaw (horizontal), then pitch (vertical), each with a quintic
///    ease at most `maxTurnRate`. The two never run at once, so the view does not swing
///    diagonally. No roll; the up vector only blends toward the next stop's up.
/// 2. **Travel** along the straight line to the predicted arrival pose (shortest path, no
///    teleport), eyes fixed on the destination, up vector held (no roll). The speed is a smooth
///    function of position: the distance to the body being left grows with a jerk-limited
///    ramp (nothing near the camera sweeps past fast), the middle is fast, and the arrival
///    keeps the gentle build-40 profile. It is lowered wherever the gaze would otherwise turn
///    faster than `maxTravelTurnRate`. Start and goal are at rest.
/// The field of view never changes. Used by the tour, the body picker and orbit taps.
public enum ComfortFlight {
    /// Peak turn rate in place (rad/s).
    public static let maxTurnRate = rad(50)
    /// Peak gaze turn rate while moving (rad/s).
    public static let maxTravelTurnRate = rad(22)
    /// Arrival (as in build 40, which the owner likes): zoom rate ≤ `endZoomRate` e-folds/s
    /// of the destination distance, decelerating at `endZoomAccel` e-folds/s², then a short
    /// C1 rise to `maxZoomRate` for the fast middle.
    public static let endZoomRate = 0.65
    public static let endZoomAccel = 0.3
    /// E-folds over which arrival/departure rises from `endZoomRate` to `maxZoomRate`.
    /// Short so the cruise starts at modest φ; the last `d0` e-folds stay on the gentle law.
    public static let midRiseWidth = 1.2
    /// Peak apparent growth/shrink of the nearest end body in the middle (e-folds of distance per
    /// second; 16 ≈ a very fast cruise). Raised in build 42 so AU-scale gaps spend well under a second at
    /// cruise; the close departure/arrival laws are unchanged.
    public static let maxZoomRate = 16.0
    /// Departure: close in, the distance to the body being left grows with a jerk-limited ramp,
    /// rate = `departGain · φ^(2/3)` e-folds/s. Once the mid/arrival envelope (`endSpeed`) is
    /// faster, that takes over so the cruise is reached at modest φ without changing the
    /// close-in feel (build 41 used the jerk law all the way, which delayed the middle).
    public static let departGain = 1.2
    /// Turns smaller than this are skipped (the travel just starts).
    public static let minTurnAngle = rad(0.5)
    /// Peak/mean speed of the quintic ease 6x⁵−15x⁴+10x³.
    static let quinticPeak = 1.875
    /// Geometric node spacing of the travel timetable (e-fold step of the distance to an end).
    static let nodeStep = 0.03

    public struct Plan: Equatable, Sendable {
        public var from: CameraPose
        public var to: CameraPose
        /// In-place yaw (horizontal) seconds, then pitch (vertical) seconds. One axis at a
        /// time so the horizon never tilts diagonally. `turnSeconds` is their sum.
        public var yawSeconds: Double
        public var pitchSeconds: Double
        public var turnSeconds: Double { yawSeconds + pitchSeconds }
        /// Travel timetable at nodes spaced geometrically from both ends: distance travelled
        /// along the line (km), time since the travel began (s) and speed (km/s).
        public var travelX: [Double]
        public var travelTimes: [Double]
        public var travelSpeeds: [Double]
        public var arrivalJd: Double
        public var travelSeconds: Double { travelTimes.last ?? 0 }
        public var duration: Double { turnSeconds + travelSeconds }

        /// Pose `time` seconds after departure.
        public func pose(at time: Double) -> CameraPose { ComfortFlight.pose(self, at: time) }
        /// Pose at progress 0…1 of the whole flight.
        public func pose(progress u: Double) -> CameraPose { pose(at: min(max(u, 0), 1) * duration) }
    }

    // MARK: Planning

    static func viewDir(_ p: CameraPose) -> V3 {
        let d = p.lookAt - p.position
        return length(d) > 1e-9 ? normalize(d) : V3(1, 0, 0)
    }

    /// Angle the view turns in place before travelling.
    public static func turnAngle(from: CameraPose, to: CameraPose) -> Double {
        let d1 = to.lookAt - from.position
        guard length(d1) > 1e-9 else { return 0 }
        return angle(viewDir(from), normalize(d1))
    }

    /// Minimum duration of one axis of the in-place turn (yaw or pitch).
    static let minAxisSeconds = 0.4

    public static func turnSeconds(from: CameraPose, to: CameraPose) -> Double {
        let t = axisTurn(from: from, to: to)
        return t.yawSeconds + t.pitchSeconds
    }

    /// Yaw (around world-up) then pitch, or a single great-circle slerp when the view is too
    /// close to the poles for a stable yaw. Durations use the quintic peak so the instantaneous
    /// rate stays at or under `maxTurnRate`.
    static func axisTurn(from: CameraPose, to: CameraPose) -> (
        yawSeconds: Double, pitchSeconds: Double, useSlerp: Bool,
        az0: Double, el0: Double, az1: Double, el1: Double, worldUp: V3
    ) {
        // Horizon is ecliptic north, not the destination pose's already-orthogonalised up
        // (that up is tilted whenever the next stop looks up or down).
        let worldUp = V3(0, 0, 1)
        let d0 = viewDir(from)
        let target = to.lookAt - from.position
        let d1 = length(target) > 1e-9 ? normalize(target) : d0
        let (az0, el0) = azEl(d0, up: worldUp)
        let (az1, el1) = azEl(d1, up: worldUp)
        let dAz = wrapPi(az1 - az0)
        let dEl = el1 - el0
        let upA = angle(unit(from.up), worldUp)
        // Yaw around Z is a spin only when we *start* looking nearly at a pole.
        let useSlerp = abs(el0) > rad(80)
        func axisTime(_ a: Double) -> Double {
            if abs(a) < 1e-6 { return 0 }
            if abs(a) < minTurnAngle { return 0.15 }
            return max(minAxisSeconds, quinticPeak * abs(a) / maxTurnRate)
        }
        if useSlerp {
            let m = max(angle(d0, d1), upA * 0.5)
            let t = m < minTurnAngle ? 0 : max(minAxisSeconds, quinticPeak * m / maxTurnRate)
            return (t, 0, true, az0, el0, az1, el1, worldUp)
        }
        return (axisTime(dAz), axisTime(max(abs(dEl), upA * 0.5)), false, az0, el0, az1, el1, worldUp)
    }

    /// Azimuth (around `up`, radians, from a stable reference) and elevation (0 = level).
    static func azEl(_ dir: V3, up: V3) -> (Double, Double) {
        let u = unit(up), d = unit(dir)
        let el = asin(max(-1, min(1, dot(d, u))))
        let ref = abs(u.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)
        let xAxis = unit(ref - u * dot(ref, u))
        let yAxis = cross(u, xAxis)
        let proj = d - u * dot(d, u)
        if length(proj) < 1e-12 { return (0, el) }
        return (atan2(dot(proj, yAxis), dot(proj, xAxis)), el)
    }

    static func dirFrom(az: Double, el: Double, up: V3) -> V3 {
        let u = unit(up)
        let ref = abs(u.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)
        let xAxis = unit(ref - u * dot(ref, u))
        let yAxis = cross(u, xAxis)
        return normalize(cos(el) * (cos(az) * xAxis + sin(az) * yAxis) + sin(el) * u)
    }

    static func wrapPi(_ a: Double) -> Double {
        var x = (a + .pi).truncatingRemainder(dividingBy: 2 * .pi)
        if x < 0 { x += 2 * .pi }
        return x - .pi
    }

    /// Camera up with a level horizon (no roll) given a world-up and a view direction.
    static func levelUp(_ up: V3, dir: V3) -> V3 {
        let u = unit(up), d = unit(dir)
        let p = u - d * dot(u, d)
        if length(p) > 1e-9 { return normalize(p) }
        return unit(cross(d, abs(d.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)))
    }

    /// Gentle arrival / fast-middle speed limit (e-folds/s) at log-distance `d` from the goal.
    /// The last `d0` e-folds are exactly the build-40 law (decelerate at `endZoomAccel` up to
    /// `endZoomRate`). Further out, a C1 Hermite rises to `maxZoomRate` over `midRiseWidth`
    /// e-folds so the cruise begins at modest φ.
    static func endSpeed(_ d: Double) -> Double {
        let d0 = endZoomRate * endZoomRate / (2 * endZoomAccel)
        if d <= d0 { return (2 * endZoomAccel * max(d, 0)).squareRoot() }
        let w = midRiseWidth
        let z = min(1, (d - d0) / w)
        let y0 = endZoomRate, y1 = maxZoomRate
        let m0 = (endZoomAccel / endZoomRate) * w, m1 = 0.0
        let z2 = z * z, z3 = z2 * z
        let v = (2 * z3 - 3 * z2 + 1) * y0 + (z3 - 2 * z2 + z) * m0
            + (-2 * z3 + 3 * z2) * y1 + (z3 - z2) * m1
        return min(max(v, 0), maxZoomRate)
    }

    /// Departure speed limit (e-folds/s) at log-distance `d` from the start: jerk-limited
    /// start (∝ d^(2/3)), smoothly capped at `maxZoomRate`.
    static func departSpeed(_ d: Double) -> Double {
        let close = departGain * pow(max(d, 0), 2.0 / 3.0)
        // Close-in: jerk-limited start. Further out: the same mid envelope as the arrival,
        // so a long hop reaches `maxZoomRate` after a couple of e-folds, not ten.
        return smoothMin(max(close, endSpeed(d)), maxZoomRate)
    }

    /// Smooth minimum (p-norm); exact 0 if any input is 0, ignores infinities.
    static func smoothMin(_ v: Double...) -> Double {
        var sum = 0.0
        for x in v where x.isFinite {
            if x <= 0 { return 0 }
            sum += pow(x, -6)
        }
        return sum > 0 ? pow(sum, -1.0 / 6) : .infinity
    }

    /// Travel timetable along the straight line from the departure to the arrival position.
    /// Speed law w(x) (km/s at distance x along the line): the smooth minimum of
    /// - the departure limit on the distance to the body being left,
    /// - the arrival limit on the distance to the destination,
    /// - a cap on how fast the gaze toward the destination turns.
    /// Start and goal are at rest. Nodes are spaced geometrically from both ends so the slow
    /// parts are finely resolved.
    static func travelTable(from: CameraPose, to: CameraPose) -> (x: [Double], t: [Double], w: [Double]) {
        let p0 = from.position, p1 = to.position, G = to.lookAt
        let D = length(p1 - p0)
        if D < 1 { return ([0], [0], [0]) }
        let u = (p1 - p0) / D
        let r0 = max(length(from.position - from.lookAt), 1)
        let r1 = max(length(p1 - G), 1)
        // Nodes.
        var xs: [Double] = [0, D]
        var e = 0.0
        while true {
            e += nodeStep
            let a = r0 * (exp(e) - 1), b = D - r1 * (exp(e) - 1)
            if a < D * 0.5 { xs.append(a) }
            if b > D * 0.5 { xs.append(b) }
            if a >= D * 0.5 && b <= D * 0.5 { break }
            if e > 40 { break }
        }
        xs.append(D * 0.5)
        xs.sort()
        var nodes: [Double] = []
        for x in xs where nodes.isEmpty || x - nodes.last! > 1e-12 * D { nodes.append(x) }
        let n = nodes.count
        func gaze(_ x: Double) -> V3 {
            let d = G - (p0 + u * x)
            return length(d) > 1e-9 ? normalize(d) : normalize(G - p1 + V3(1e-9, 0, 0))
        }
        func limit(_ x: Double, cap: Double) -> Double {
            let ds = x + r0, dg = D - x + r1
            let ws = departSpeed(log(ds / r0)) * ds
            let wg = endSpeed(log(dg / r1)) * dg
            return smoothMin(ws, wg, cap)
        }
        // Gaze cap per segment.
        var segCap = [Double](repeating: .infinity, count: n - 1)
        var gPrev = gaze(nodes[0])
        for k in 0..<(n - 1) {
            let gk = gaze(nodes[k + 1])
            let ang = angle(gPrev, gk)
            if ang > 1e-12 { segCap[k] = maxTravelTurnRate * (nodes[k + 1] - nodes[k]) / ang }
            gPrev = gk
        }
        var t = [Double](repeating: 0, count: n)
        var w = [Double](repeating: 0, count: n)
        for k in 0..<(n - 1) {
            let dx = nodes[k + 1] - nodes[k]
            let wm = limit(0.5 * (nodes[k] + nodes[k + 1]), cap: segCap[k])
            t[k + 1] = t[k] + dx / max(wm, 1e-9)
        }
        for k in 0..<n {
            let cap = min(k > 0 ? segCap[k - 1] : .infinity, k < n - 1 ? segCap[k] : .infinity)
            w[k] = (k == 0 || k == n - 1) ? 0 : limit(nodes[k], cap: cap)
        }
        return (nodes, t, w)
    }

    public static func makePlan(from: CameraPose, to: CameraPose, arrivalJd: Double) -> Plan {
        let tab = travelTable(from: from, to: to)
        let axes = axisTurn(from: from, to: to)
        return Plan(from: from, to: to, yawSeconds: axes.yawSeconds, pitchSeconds: axes.pitchSeconds,
                    travelX: tab.x, travelTimes: tab.t, travelSpeeds: tab.w, arrivalJd: arrivalJd)
    }

    /// Plan a flight leaving now (`jd`) with simulated time at `daysPerSecond`; the
    /// destination is taken at the predicted arrival date so the path stays straight.
    public static func plan(from: CameraPose, jd: Double, daysPerSecond: Double,
                            arrival: (Double) -> CameraPose) -> Plan {
        var p = makePlan(from: from, to: arrival(jd), arrivalJd: jd)
        for _ in 0..<2 {
            let ajd = jd + p.duration * daysPerSecond
            p = makePlan(from: from, to: arrival(ajd), arrivalJd: ajd)
        }
        p.arrivalJd = jd + p.duration * daysPerSecond
        p.to = arrival(p.arrivalJd)
        return p
    }

    // MARK: Pose

    public static func pose(_ plan: Plan, at time: Double) -> CameraPose {
        let from = plan.from, to = plan.to
        if time <= 0 { return from }
        if time >= plan.duration { return to }
        let tt = plan.turnSeconds
        if time < tt {
            let axes = axisTurn(from: from, to: to)
            let d0 = viewDir(from)
            let target = to.lookAt - from.position
            let d1 = length(target) > 1e-9 ? normalize(target) : d0
            var dir: V3
            if axes.useSlerp {
                dir = slerpDir(d0, d1, quintic(time / max(tt, 1e-9)), hint: unit(to.up))
            } else if time < axes.yawSeconds {
                let w = quintic(axes.yawSeconds > 0 ? time / axes.yawSeconds : 1)
                let az = axes.az0 + wrapPi(axes.az1 - axes.az0) * w
                dir = dirFrom(az: az, el: axes.el0, up: axes.worldUp)
            } else {
                let w = quintic(axes.pitchSeconds > 0 ? (time - axes.yawSeconds) / axes.pitchSeconds : 1)
                dir = w >= 1 - 1e-9 ? d1 : dirFrom(az: axes.az1, el: axes.el0 + (axes.el1 - axes.el0) * w, up: axes.worldUp)
            }
            // The last instant of the turn must already look at the travel target.
            if time >= tt - 1e-9 { dir = d1 }
            let l0 = length(from.lookAt - from.position), l1 = max(length(target), 1)
            let l = max(l0 + (l1 - l0) * quintic(time / max(tt, 1e-9)), 1)
            let upBlend = slerpDir(unit(from.up), unit(to.up), quintic(time / max(tt, 1e-9)), hint: dir)
            return CameraPose(position: from.position, lookAt: from.position + dir * l,
                              up: levelUp(upBlend, dir: dir))
        }
        let D = length(to.position - from.position)
        let x = travelDistance(plan, time - tt)
        let pos = D > 1 ? from.position + (to.position - from.position) * (x / D) : to.position
        return CameraPose(position: pos, lookAt: to.lookAt, up: to.up)
    }

    /// Distance travelled (km) `time` seconds into the travel: cubic Hermite between nodes using
    /// the planned node speeds, so position and speed are continuous.
    static func travelDistance(_ plan: Plan, _ time: Double) -> Double {
        let x = plan.travelX, t = plan.travelTimes, w = plan.travelSpeeds
        let n = t.count
        guard n > 1, let T = t.last, let D = x.last else { return x.last ?? 0 }
        if time <= 0 { return 0 }
        if time >= T { return D }
        var lo = 0, hi = n - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if t[m] <= time { lo = m } else { hi = m } }
        let h = t[hi] - t[lo]
        guard h > 1e-12 else { return x[hi] }
        let s = (time - t[lo]) / h
        let s2 = s * s, s3 = s2 * s
        let v = (2 * s3 - 3 * s2 + 1) * x[lo] + (s3 - 2 * s2 + s) * (w[lo] * h)
            + (-2 * s3 + 3 * s2) * x[hi] + (s3 - s2) * (w[hi] * h)
        return min(D, max(x[lo], v))
    }

    // MARK: Dwell

    /// Effective "orbit seconds" for a stop of `total` seconds: speed ramps smoothly from 0
    /// over `ramp` seconds after arrival and back to 0 over the last `ramp` seconds, so the
    /// settled drift neither starts nor stops with a jerk. Reaches `total − ramp` at the end.
    public static func dwellProgress(_ t: Double, total: Double, ramp: Double) -> Double {
        let R = min(ramp, total / 2)
        guard R > 0 else { return min(max(t, 0), total) }
        let full = total - R
        if t <= 0 { return 0 }
        if t >= total { return full }
        func ramped(_ x: Double) -> Double { R * (x * x * x - 0.5 * x * x * x * x) }
        if t < R { return ramped(t / R) }
        if t <= total - R { return R * 0.5 + (t - R) }
        return full - ramped((total - t) / R)
    }

    // MARK: Helpers

    public static func quintic(_ x: Double) -> Double {
        let c = min(1, max(0, x))
        return c * c * c * (c * (c * 6 - 15) + 10)
    }

    static func unit(_ v: V3) -> V3 { length(v) > 1e-12 ? normalize(v) : V3(0, 0, 1) }

    public static func angle(_ a: V3, _ b: V3) -> Double {
        // atan2 form: accurate for tiny and near-180° angles.
        atan2(length(cross(a, b)), dot(a, b))
    }

    /// Great-circle interpolation between unit vectors (no sign flip). For opposite vectors
    /// the turn goes around `hint` (projected), i.e. a level yaw rather than over the top.
    public static func slerpDir(_ a: V3, _ b: V3, _ t: Double, hint: V3) -> V3 {
        let th = angle(a, b)
        if th < 1e-9 { return a }
        var axis = cross(a, b)
        if length(axis) < 1e-6 * max(1, th) || th > .pi - 1e-6 {
            axis = hint - a * dot(hint, a)
            if length(axis) < 1e-9 { axis = cross(a, abs(a.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)) }
        }
        let k = normalize(axis)
        let phi = th * t
        // Rodrigues rotation of a about k by phi.
        return a * cos(phi) + cross(k, a) * sin(phi) + k * dot(k, a) * (1 - cos(phi))
    }
}

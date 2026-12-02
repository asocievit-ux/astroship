import Foundation
import simd

/// Tour-mode flight tuned against motion sickness.
///
/// Rotation and translation never happen fast at the same time:
/// 1. **Turn** in place: the view turns from where it looks now to the next body, at most
///    `maxTurnRate` (quintic ease, no jerk; roll only blends toward the next stop's up vector
///    during this slow turn).
/// 2. **Travel** along the straight line to the predicted arrival pose (shortest path, no
///    teleport), eyes fixed on the destination, up vector held (no roll). Progress is planned
///    in log-distance, so the destination grows on screen at a steady, capped rate instead of
///    rushing up at the end, and the speed is lowered wherever the gaze would otherwise turn
///    faster than `maxTravelTurnRate` (e.g. swinging round to a planet's sunlit side). Speed
///    starts and ends at rest with a capped acceleration.
/// The field of view never changes. Used by the tour, the body picker and orbit taps.
public enum ComfortFlight {
    /// Peak turn rate in place (rad/s).
    public static let maxTurnRate = rad(40)
    /// Peak gaze turn rate while moving (rad/s).
    public static let maxTravelTurnRate = rad(14)
    /// Slow-fast-slow: near each end the speed follows the gentle build-39 profile (zoom rate
    /// ≤ `endZoomRate` e-folds/s, accelerating at `endZoomAccel` e-folds/s²); further from the
    /// ends it keeps accelerating faster (`midZoomAccel`) up to `maxZoomRate` for the fast middle.
    public static let endZoomRate = 0.65
    public static let endZoomAccel = 0.3
    public static let midZoomAccel = 1.6
    /// Peak apparent growth of the destination in the middle (e-folds of distance per second;
    /// 2.8 ≈ ×16/s).
    public static let maxZoomRate = 2.8
    /// Turns smaller than this are skipped (the travel just starts).
    public static let minTurnAngle = rad(0.5)
    /// Peak/mean speed of the quintic ease 6x⁵−15x⁴+10x³.
    static let quinticPeak = 1.875
    static let grid = 480

    public struct Plan: Equatable, Sendable {
        public var from: CameraPose
        public var to: CameraPose
        public var turnSeconds: Double
        /// Travel timetable: time (s from travel start) at evenly spaced log-distance steps,
        /// and the planned speed (e-folds/s) at each step.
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

    public static func turnSeconds(from: CameraPose, to: CameraPose) -> Double {
        let a = turnAngle(from: from, to: to)
        let upA = angle(unit(from.up), unit(to.up))
        let m = max(a, upA * 0.5)
        if m < minTurnAngle { return 0 }
        return max(1.2, quinticPeak * m / maxTurnRate)
    }

    /// Log-distance travel geometry: ρ = |p − P1| + r with r = |P1 − G|, from ρ0 down to r.
    struct Travel {
        let p0: V3, p1: V3, g: V3, r: Double, rho0: Double
        init(from: CameraPose, to: CameraPose) {
            p0 = from.position; p1 = to.position; g = to.lookAt
            r = max(length(p1 - g), 1)
            rho0 = length(p0 - p1) + r
        }
        var span: Double { log(rho0 / r) }
        /// Position at log-progress `s` (0 = departure, 1 = arrival).
        func position(_ s: Double) -> V3 {
            let c = min(max(s, 0), 1)
            if rho0 - r < 1e-9 { return p1 }
            let rho = exp(log(rho0) * (1 - c) + log(r) * c)
            return p1 + (p0 - p1) * ((rho - r) / (rho0 - r))
        }
        func gaze(_ s: Double) -> V3 {
            let d = g - position(s)
            return length(d) > 1e-9 ? normalize(d) : normalize(g - p1 + V3(1e-9, 0, 0))
        }
    }

    /// Speed limit (e-folds/s) at log-distance `d` from the start or the goal: the gentle
    /// end profile first, then faster acceleration toward the fast middle.
    static func endSpeed(_ d: Double) -> Double {
        let d0 = endZoomRate * endZoomRate / (2 * endZoomAccel)
        if d <= d0 { return (2 * endZoomAccel * max(d, 0)).squareRoot() }
        return (endZoomRate * endZoomRate + 2 * midZoomAccel * (d - d0)).squareRoot()
    }

    /// Time table for the travel: velocity planning on a log-distance grid with the zoom-rate,
    /// gaze-rate and acceleration caps (forward/backward passes), starting and ending at rest.
    static func travelTable(from: CameraPose, to: CameraPose) -> (t: [Double], v: [Double]) {
        let tr = Travel(from: from, to: to)
        let L = tr.span
        let n = grid
        if L < 1e-6 { let z = [Double](repeating: 0, count: n + 1); return (z, z) }
        let dl = L / Double(n)
        // Speed caps per node, in e-folds per second.
        var v = [Double](repeating: maxZoomRate, count: n + 1)
        var gPrev = tr.gaze(0)
        var turn = [Double](repeating: 0, count: n + 1)
        for k in 1...n {
            let gk = tr.gaze(Double(k) / Double(n))
            turn[k] = angle(gPrev, gk) / dl   // rad per e-fold
            gPrev = gk
        }
        for k in 0...n {
            let a = max(turn[k], turn[min(k + 1, n)], turn[max(k - 1, 0)])
            if a > 1e-12 { v[k] = min(v[k], maxTravelTurnRate / a) }
            v[k] = min(v[k], endSpeed(Double(k) * dl), endSpeed(Double(n - k) * dl))
        }
        v[0] = 0; v[n] = 0
        let A = midZoomAccel
        for k in 1...n { v[k] = min(v[k], (v[k - 1] * v[k - 1] + 2 * A * dl).squareRoot()) }
        for k in stride(from: n - 1, through: 0, by: -1) { v[k] = min(v[k], (v[k + 1] * v[k + 1] + 2 * A * dl).squareRoot()) }
        var t = [Double](repeating: 0, count: n + 1)
        for k in 1...n {
            // Exact time across a segment with constant acceleration between the node speeds.
            let vs = v[k - 1] + v[k]
            t[k] = t[k - 1] + (vs > 1e-12 ? 2 * dl / vs : 0)
        }
        return (t, v)
    }

    public static func makePlan(from: CameraPose, to: CameraPose, arrivalJd: Double) -> Plan {
        let tab = travelTable(from: from, to: to)
        return Plan(from: from, to: to, turnSeconds: turnSeconds(from: from, to: to),
                    travelTimes: tab.t, travelSpeeds: tab.v, arrivalJd: arrivalJd)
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
            let w = quintic(time / tt)
            let d0 = viewDir(from)
            let target = to.lookAt - from.position
            let d1 = length(target) > 1e-9 ? normalize(target) : d0
            let dir = slerpDir(d0, d1, w, hint: unit(to.up))
            let l0 = length(from.lookAt - from.position), l1 = length(target)
            let l = max(l0 + (l1 - l0) * w, 1)
            return CameraPose(position: from.position, lookAt: from.position + dir * l,
                              up: slerpDir(unit(from.up), unit(to.up), w, hint: dir))
        }
        let s = travelProgress(plan.travelTimes, plan.travelSpeeds, time - tt)
        let pos = Travel(from: from, to: to).position(s)
        return CameraPose(position: pos, lookAt: to.lookAt, up: to.up)
    }

    /// Log-progress 0…1 at `time` seconds into the travel (constant acceleration per segment).
    static func travelProgress(_ t: [Double], _ v: [Double], _ time: Double) -> Double {
        let n = t.count - 1
        guard n > 0, v.count == t.count, let T = t.last, T > 0 else { return 1 }
        if time <= 0 { return 0 }
        if time >= T { return 1 }
        var lo = 0, hi = n
        while hi - lo > 1 { let m = (lo + hi) / 2; if t[m] <= time { lo = m } else { hi = m } }
        let dl = 1.0 / Double(n)
        let seg = t[hi] - t[lo]
        guard seg > 1e-12 else { return Double(hi) * dl }
        let tau = time - t[lo]
        let v0 = v[lo], v1 = v[hi]   // e-folds/s; the ratio below is unit-free
        let acc = (v1 - v0) / seg
        let d = (v0 * tau + 0.5 * acc * tau * tau) / (v0 * seg + 0.5 * acc * seg * seg)
        return min(1, (Double(lo) + min(1, max(0, d))) * dl)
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

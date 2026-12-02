import Foundation
import simd

/// The camera flight for the body picker and an orbit tap. (Tour legs use the slower,
/// motion-sickness-safe `ComfortFlight` since build 39.)
///
/// The path is a straight line from the departure pose to the destination's predicted
/// arrival pose (the shortest way; no arcs, pull-backs or jumps). Speed eases in over 1 s,
/// cruises at constant speed for 1.5–5 s (longer for longer hops), and eases out over 2.5 s.
public enum TourFlight {
    public static let easeInSeconds = 1.0
    public static let easeOutSeconds = 2.5

    /// Constant-speed middle of the flight, 1.5–5 s depending on the distance flown.
    public static func cruiseTime(from: CameraPose, to: CameraPose) -> Double {
        let gap = length(from.position - to.position)
        return min(5.0, max(1.5, 1.5 + 1.15 * log10(max(gap, 1e4) / 1e5)))
    }

    public static func duration(from: CameraPose, to: CameraPose) -> Double {
        easeInSeconds + cruiseTime(from: from, to: to) + easeOutSeconds
    }

    /// A planned flight: the destination pose at the predicted arrival date.
    public struct Plan: Equatable, Sendable {
        public var from: CameraPose
        public var to: CameraPose
        public var duration: Double
        public var arrivalJd: Double

        public init(from: CameraPose, to: CameraPose, duration: Double, arrivalJd: Double) {
            self.from = from; self.to = to; self.duration = duration; self.arrivalJd = arrivalJd
        }
    }

    /// Plan a flight that leaves `from` now (`jd`) while simulated time runs at `daysPerSecond`.
    /// The destination is evaluated at the arrival date, so the camera flies a straight line
    /// to where the body will be instead of chasing it (which would curve the path).
    public static func plan(from: CameraPose, jd: Double, daysPerSecond: Double,
                            arrival: (Double) -> CameraPose) -> Plan {
        var to = arrival(jd)
        var T = duration(from: from, to: to)
        for _ in 0..<2 {
            to = arrival(jd + T * daysPerSecond)
            T = duration(from: from, to: to)
        }
        let arrivalJd = jd + T * daysPerSecond
        return Plan(from: from, to: arrival(arrivalJd), duration: T, arrivalJd: arrivalJd)
    }

    /// Peak path speed (ds/dt in 1/s) during the constant-speed cruise.
    public static func cruisePathSpeed(duration: Double) -> Double {
        let (te, tc, tl) = phases(duration)
        return 1 / max(te * 0.5 + tc + tl * 0.5, 1e-6)
    }

    private static func phases(_ duration: Double) -> (Double, Double, Double) {
        let T = max(duration, 1e-6)
        let te = min(easeInSeconds, T * 0.5)
        let tl = min(easeOutSeconds, max(0, T - te))
        return (te, max(0, T - te - tl), tl)
    }

    /// Path parameter in [0, 1] for progress `t` (0...1) of a flight lasting `duration` seconds.
    /// The speed ramps are smooth (zero speed at both ends) and meet the cruise speed with
    /// matching slope.
    public static func pathU(_ t: Double, duration: Double) -> Double {
        let u = min(max(t, 0), 1)
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        let (te, tc, tl) = phases(duration)
        let vc = 1 / max(te * 0.5 + tc + tl * 0.5, 1e-6)
        let time = u * max(duration, 1e-6)
        if time < te {
            let tau = time / te
            return vc * te * (tau * tau * tau - 0.5 * tau * tau * tau * tau)
        }
        let sIn = vc * te * 0.5
        if time <= te + tc { return sIn + vc * (time - te) }
        let tauOut = (time - (te + tc)) / max(tl, 1e-6)
        let ds = vc * tl * (tauOut - tauOut * tauOut * tauOut + 0.5 * tauOut * tauOut * tauOut * tauOut)
        return min(1, sIn + vc * tc + ds)
    }

    /// Camera pose at progress `t` (0...1). Position moves on the straight segment; the look
    /// direction and up finish turning when the ease-out starts and then hold, so a moon's
    /// parent stays framed on the final approach without an orientation jerk.
    public static func pose(from: CameraPose, to: CameraPose, t: Double, duration: Double? = nil) -> CameraPose {
        let u = min(max(t, 0), 1)
        if u <= 0 { return from }
        if u >= 1 { return to }
        let T = duration ?? Self.duration(from: from, to: to)
        let s = pathU(u, duration: T)
        let lookT = max(T - easeOutSeconds, easeInSeconds)
        let lookS = pathU(min(1, (u * T) / lookT), duration: lookT)
        return CameraPose(position: mix(from.position, to.position, s),
                          lookAt: mix(from.lookAt, to.lookAt, lookS),
                          up: slerpUnit(from.up, to.up, lookS))
    }

    /// Shortest distance from `p` to the segment `a`–`b` (km).
    public static func pointToSegment(_ p: V3, _ a: V3, _ b: V3) -> Double {
        let ab = b - a
        let l2 = length_squared(ab)
        if l2 < 1e-12 { return length(p - a) }
        let t = min(1, max(0, dot(p - a, ab) / l2))
        return length(p - (a + ab * t))
    }

    public static func mix(_ a: V3, _ b: V3, _ t: Double) -> V3 { a + (b - a) * t }

    public static func slerpUnit(_ a: V3, _ b: V3, _ t: Double) -> V3 {
        var aa = a, bb = b
        let la = length(aa), lb = length(bb)
        if la < 1e-8 { return lb < 1e-8 ? V3(0, 0, 1) : bb / lb }
        if lb < 1e-8 { return aa / la }
        aa /= la; bb /= lb
        var d = dot(aa, bb)
        if d < 0 { bb = -bb; d = -d }
        if d > 0.9995 { return normalize(aa + (bb - aa) * t) }
        let th = acos(min(1, d))
        let s = sin(th)
        return (aa * sin((1 - t) * th) + bb * sin(t * th)) / s
    }
}

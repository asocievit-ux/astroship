import Foundation
import simd

/// Interpolation for a tour camera move.
///
/// Departure: the first 2 seconds are a gentle ease-in (zero speed at t = 0,
/// accelerating smoothly). Mid-flight is a constant-speed straight line to the
/// next body. Arrival: the last 2 seconds ease out to rest. Position, look-at
/// and up all share this profile so orientation cannot jerk or whip-pan.
public enum TourFlight {
    /// Ease-in / ease-out length in seconds on a tour fly.
    public static let easeSeconds = 2.0

    public static func duration(from: CameraPose, to: CameraPose) -> Double {
        let gap = length(from.position - to.position)
        // 2 s ease-in + cruise + 2 s ease-out. Cruise grows slowly with distance.
        let cruise = min(5.0, max(1.5, 1.5 + 1.15 * log10(max(gap, 1e4) / 1e5)))
        return 2 * easeSeconds + cruise
    }

    /// Path parameter in [0, 1] for progress `t` (0...1) of a flight lasting `duration` seconds.
    /// Smoothstep speed ramps give a zero first derivative at both ends and a continuous
    /// (C1) match to the constant cruise speed.
    public static func pathU(_ t: Double, duration: Double) -> Double {
        let u = min(max(t, 0), 1)
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        let T = max(duration, 1e-6)
        let te = min(easeSeconds, T * 0.5)
        let tl = te
        let tc = max(0, T - te - tl)
        // ∫ease-in = vc * te / 2, cruise = vc * tc, ∫ease-out = vc * tl / 2
        let denom = te * 0.5 + tc + tl * 0.5
        let vc = 1 / max(denom, 1e-6)
        let time = u * T
        if time < te {
            let tau = time / te
            // ∫ smoothstep = tau^3 - 0.5 tau^4
            return vc * te * (tau * tau * tau - 0.5 * tau * tau * tau * tau)
        }
        let sIn = vc * te * 0.5
        if time <= te + tc {
            return sIn + vc * (time - te)
        }
        let sCruise = vc * tc
        let tauOut = (time - (te + tc)) / max(tl, 1e-6)
        // ∫ (1 - smoothstep) = tau - tau^3 + 0.5 tau^4
        let ds = vc * tl * (tauOut - tauOut * tauOut * tauOut + 0.5 * tauOut * tauOut * tauOut * tauOut)
        return min(1, sIn + sCruise + ds)
    }

    /// Picker approach: a straight line from the current camera to the arrival pose (no arcs),
    /// looking at the (live) target almost immediately, with the last stretch easing out.
    public static func approach(from: CameraPose, to: CameraPose, t: Double) -> CameraPose {
        let u = min(max(t, 0), 1)
        if u >= 1 { return to }
        if u <= 0 { return from }
        let span = max(length(to.position - from.position), 1)
        // Progress along the segment: long flights cruise, then ease-out the last stretch;
        // short hops just smooth so we never reverse along the path.
        let s: Double
        if span <= 460_000 {
            s = smoother(u)
        } else {
            let remaining = mixDistance(from: span, to: 0, u: u)
            s = min(1, max(0, 1 - remaining / span))
        }
        let pos = mix(from.position, to.position, s)
        let lookT = smoother(min(1, u / 0.28))
        let look = mix(from.lookAt, to.lookAt, lookT)
        let up = slerpUnit(from.up, to.up, smoother(u))
        return CameraPose(position: pos, lookAt: look, up: up)
    }

    public static func interpolate(from: CameraPose, to: CameraPose, t: Double,
                                   duration: Double? = nil) -> CameraPose {
        let u = min(max(t, 0), 1)
        // Exact endpoints: a tour fly must start on the current pose and finish on
        // the live destination with no last-frame mix or snap.
        if u <= 0 { return from }
        if u >= 1 { return to }
        let T = duration ?? Self.duration(from: from, to: to)
        let s = pathU(u, duration: T)
        let pos = mix(from.position, to.position, s)
        let look = mix(from.lookAt, to.lookAt, s)
        let up = slerpUnit(from.up, to.up, s)
        return CameraPose(position: pos, lookAt: look, up: up)
    }

    /// Distance to the target: a single ease-in-out so leaving and arriving are both
    /// slow, with no mid-flight slope break. Never recede: a short hop must not pull
    /// the camera out to a larger distance than it started at.
    public static func mixDistance(from d0: Double, to d1: Double, u: Double) -> Double {
        let u = min(max(u, 0), 1)
        // Already as close as (or closer than) the destination — just ease-in-out.
        if d0 <= d1 * 1.15 {
            return mix(d0, d1, smoother(u))
        }
        // Never recede on a short hop (Phobos→Deimos must not pull out to 400,000 km).
        let dest = min(d0, d1)
        return mix(d0, dest, smoother(u))
    }

    public static func mix(_ a: V3, _ b: V3, _ t: Double) -> V3 { a + (b - a) * t }
    public static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    public static func smooth(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return c * c * (3 - 2 * c)
    }

    /// Zero first *and* second derivatives at both ends — slower leave and settle than `smooth`.
    public static func smoother(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return c * c * c * (c * (c * 6 - 15) + 10)
    }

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

import Foundation
import simd

/// Interpolation for a camera flight to a body (tour and picker).
///
/// The path is a straight line. A gentle ease-in (zero speed at departure) is followed
/// by a constant-speed cruise and a gentle ease-out. Tour flights ease out over 3 s
/// so the last stretch creeps in slowly; picker (planet-selection) flights ease out
/// over 2.5 s. Position, look-at and up share this profile so nothing jerks or whip-pans.
public enum TourFlight {
    /// Historic shared ease length (equals `easeInSeconds`). Prefer the specific constants.
    public static let easeSeconds = 1.0
    public static let easeInSeconds = 1.0
    /// Tour arrival deceleration. Longer than the picker's 2.5 s so the last part creeps in.
    public static let easeOutSeconds = 3.0
    /// Body-picker arrival deceleration (unchanged).
    public static let pickerEaseOutSeconds = 2.5

    public static func cruiseTime(from: CameraPose, to: CameraPose) -> Double {
        let gap = length(from.position - to.position)
        return min(5.0, max(1.5, 1.5 + 1.15 * log10(max(gap, 1e4) / 1e5)))
    }

    public static func duration(from: CameraPose, to: CameraPose) -> Double {
        easeInSeconds + easeOutSeconds + cruiseTime(from: from, to: to)
    }

    /// Picker flights: same cruise, 1 s ease-in, 2.5 s ease-out (unchanged).
    public static func approachDuration(from: CameraPose, to: CameraPose) -> Double {
        easeInSeconds + pickerEaseOutSeconds + cruiseTime(from: from, to: to)
    }

    /// Peak path speed (ds/dt in 1/s) during the constant-speed cruise.
    public static func cruisePathSpeed(duration: Double,
                                       easeIn: Double = easeInSeconds,
                                       easeOut: Double = easeOutSeconds) -> Double {
        let T = max(duration, 1e-6)
        let te = min(easeIn, T * 0.5)
        let tl = min(easeOut, max(0, T - te))
        let tc = max(0, T - te - tl)
        let denom = te * 0.5 + tc + tl * 0.5
        return 1 / max(denom, 1e-6)
    }

    /// Path parameter in [0, 1] for progress `t` (0...1) of a flight lasting `duration` seconds.
    /// Smoothstep speed ramps give a zero first derivative at both ends and a C1 match
    /// to the constant cruise speed.
    public static func pathU(_ t: Double, duration: Double,
                             easeIn: Double = easeInSeconds,
                             easeOut: Double = easeOutSeconds) -> Double {
        let u = min(max(t, 0), 1)
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        let T = max(duration, 1e-6)
        let te = min(easeIn, T * 0.5)
        let tl = min(easeOut, max(0, T - te))
        let tc = max(0, T - te - tl)
        let denom = te * 0.5 + tc + tl * 0.5
        let vc = 1 / max(denom, 1e-6)
        let time = u * T
        if time < te {
            let tau = time / te
            return vc * te * (tau * tau * tau - 0.5 * tau * tau * tau * tau)
        }
        let sIn = vc * te * 0.5
        if time <= te + tc {
            return sIn + vc * (time - te)
        }
        let sCruise = vc * tc
        let tauOut = (time - (te + tc)) / max(tl, 1e-6)
        let ds = vc * tl * (tauOut - tauOut * tauOut * tauOut + 0.5 * tauOut * tauOut * tauOut * tauOut)
        return min(1, sIn + sCruise + ds)
    }

    /// Straight-line picker flight (1 s ease-in, 2.5 s ease-out).
    public static func approach(from: CameraPose, to: CameraPose, t: Double,
                                duration: Double? = nil) -> CameraPose {
        let T = duration ?? approachDuration(from: from, to: to)
        return interpolate(from: from, to: to, t: t, duration: T,
                           easeIn: easeInSeconds, easeOut: pickerEaseOutSeconds)
    }

    public static func interpolate(from: CameraPose, to: CameraPose, t: Double,
                                   duration: Double? = nil,
                                   easeIn: Double = easeInSeconds,
                                   easeOut: Double = easeOutSeconds) -> CameraPose {
        let u = min(max(t, 0), 1)
        if u <= 0 { return from }
        if u >= 1 { return to }
        let T = duration ?? Self.duration(from: from, to: to)
        let s = pathU(u, duration: T, easeIn: easeIn, easeOut: easeOut)
        // Look and up finish easing at the start of the position ease-out, then hold
        // so a moon's parent stays framed on close approach, with no orientation jerk.
        let lookT = max(T - easeOut, easeIn)
        let lookS = pathU(min(1, (u * T) / lookT), duration: lookT, easeIn: easeIn, easeOut: easeOut)
        let pos = mix(from.position, to.position, s)
        let look = mix(from.lookAt, to.lookAt, lookS)
        let up = slerpUnit(from.up, to.up, lookS)
        return CameraPose(position: pos, lookAt: look, up: up)
    }

    /// Kept for tests and any remaining distance-blend callers.
    public static func mixDistance(from d0: Double, to d1: Double, u: Double) -> Double {
        let u = min(max(u, 0), 1)
        if d0 <= d1 * 1.15 {
            return mix(d0, d1, smooth(u))
        }
        let dest = min(d0, d1)
        return mix(d0, dest, smooth(u))
    }

    public static func mix(_ a: V3, _ b: V3, _ t: Double) -> V3 { a + (b - a) * t }
    public static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    public static func smooth(_ x: Double) -> Double {
        let c = min(max(x, 0), 1)
        return c * c * (3 - 2 * c)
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

import Foundation
import simd

/// Interpolation for a tour camera move. Departures and arrivals both ease slowly
/// (smoothstep / smootherstep, zero slope at both ends) so there is no abrupt speed
/// change leaving a body or settling on the next one. The target is looked at early
/// enough to stay in frame, without a sudden whip-pan.
public enum TourFlight {
    public static func duration(from: CameraPose, to: CameraPose) -> Double {
        let gap = length(from.position - to.position)
        return min(9.0, max(4.5, 5.0 + 1.15 * log10(max(gap, 1e4) / 1e5)))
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

    public static func interpolate(from: CameraPose, to: CameraPose, t: Double) -> CameraPose {
        let u = min(max(t, 0), 1)
        // Exact endpoints: a tour fly must start on the current pose and finish on
        // the live destination with no last-frame mix or snap.
        if u <= 0 { return from }
        if u >= 1 { return to }
        let target = to.lookAt
        let d0 = max(length(from.position - target), 1)
        let d1 = max(length(to.position - target), 1)
        let dist = mixDistance(from: d0, to: d1, u: u)
        let dir0 = normalize(from.position - target)
        let dir1 = normalize(to.position - target)
        // Direction can settle a little earlier than the close approach.
        let dir = slerpUnit(dir0, dir1, smoother(min(1, u / 0.85)))
        var pos = target + dir * dist
        // Lift scales with the trip (a fixed 40,000 km hop would teleport Phobos→Deimos)
        // and eases with zero slope at both ends so the flight inherits the stop's motion.
        let gap = max(length(to.position - from.position), 1)
        let liftMax = min(max(d1 * 0.6, min(40_000, gap * 0.6)), gap * 0.35)
        let ease = u * u * (1 - u) * (1 - u) * 16
        let upHint = length(to.up) > 1e-8 ? normalize(to.up) : V3(0, 0, 1)
        let lift = upHint - dir * dot(upHint, dir)
        if length(lift) > 1e-8 { pos += normalize(lift) * liftMax * ease }
        // Ease the look toward the destination — long enough to avoid a whip-pan flash,
        // short enough that the next body is in frame for most of the trip.
        let lookT = smoother(min(1, u / 0.40))
        let look = mix(from.lookAt, to.lookAt, lookT)
        let up = slerpUnit(from.up, to.up, smoother(u))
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

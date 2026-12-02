import Foundation
import simd

/// The main asteroid belt at real scale.
///
/// Each particle is one asteroid with a real-sized diameter (8–300 km, cumulative N(>D) ∝ D⁻²,
/// the bigger catalogue bodies Ceres and Vesta are drawn separately), a real orbit (a 2.1–3.3 au
/// with the Kirkwood gaps, e ≲ 0.3, i Rayleigh ~8°) and an albedo. Nothing is exaggerated:
/// a particle is drawn only as bright as that asteroid would look from the camera (H–G
/// magnitude from its size, albedo, Sun distance, camera distance and phase), so from far
/// away the belt is simply invisible, and close in, nearby asteroids show up as faint
/// star-like points (or as their true disc when the camera is right next to one).
/// Visibility fades smoothly between `fullMagnitude` and `limitMagnitude` (no popping).
public struct AsteroidBelt: Sendable {
    public struct Asteroid: Sendable {
        public var a: Double, e: Double, i: Double, node: Double, argPeri: Double, m0: Double
        public var diameterKm: Double
        public var albedo: Double
        /// Absolute magnitude H.
        public var h: Double
        /// Beyond this camera distance (km) the asteroid is fainter than `limitMagnitude`
        /// whatever its phase and Sun distance (for a cheap reject).
        public var maxVisibleKm: Double
    }

    /// Fully faded in at or brighter than this apparent magnitude.
    public static let fullMagnitude = 7.5
    /// Invisible at or fainter than this apparent magnitude (about what a phone camera with a
    /// long exposure would pick up; the star catalogue itself ends near 6.5).
    public static let limitMagnitude = 10.0
    public static let defaultCount = 24000

    public private(set) var asteroids: [Asteroid] = []
    /// Epoch of the mean anomalies.
    public let epoch = 2451545.0

    public init(count: Int = AsteroidBelt.defaultCount, seed: UInt64 = 0xA57E_401D) {
        var rng = SplitMix64(seed: seed)
        asteroids.reserveCapacity(count)
        let dMin = 8.0, dMax = 300.0
        let k = 1 - (dMin / dMax) * (dMin / dMax)
        while asteroids.count < count {
            let a = Self.sampleA(&rng)
            // Rayleigh eccentricity (σ 0.09) and inclination (σ 8°), truncated.
            let e = min(0.3, 0.09 * (-2 * log(max(1e-12, rng.unit()))).squareRoot())
            let i = min(0.5, rad(8) * (-2 * log(max(1e-12, rng.unit()))).squareRoot())
            // Keep perihelion outside Mars' typical distance and aphelion inside Jupiter's Trojans.
            if a * (1 - e) < 1.75 || a * (1 + e) > 4.2 { continue }
            let d = dMin / (1 - rng.unit() * k).squareRoot()
            // Inner belt mostly S-type (bright), outer mostly C-type (dark).
            let sType = rng.unit() < (a < 2.5 ? 0.75 : a < 2.82 ? 0.45 : 0.2)
            let p = (sType ? 0.22 : 0.06) * exp((rng.unit() - 0.5) * 0.6)
            let h = 5 * log10(1329 / (d * p.squareRoot()))
            // m ≥ H + 5 log10(r Δ) with r ≥ perihelion and the brightest (zero) phase.
            let rMin = a * (1 - e)
            let dMaxAU = pow(10, (Self.limitMagnitude - h) / 5) / rMin
            asteroids.append(Asteroid(a: a, e: e, i: i, node: rng.unit() * 2 * .pi,
                                      argPeri: rng.unit() * 2 * .pi, m0: rng.unit() * 2 * .pi,
                                      diameterKm: d, albedo: p, h: h,
                                      maxVisibleKm: dMaxAU * Frames.au))
        }
    }

    /// Semi-major axis: 2.1–3.3 au, denser in the inner/middle belt, with the 3:1 (2.50),
    /// 5:2 (2.82), 7:3 (2.95) Kirkwood gaps emptied.
    private static func sampleA(_ rng: inout SplitMix64) -> Double {
        while true {
            let a = 2.1 + rng.unit() * 1.2
            if abs(a - 2.502) < 0.025 || abs(a - 2.825) < 0.02 || abs(a - 2.958) < 0.015 { continue }
            // Mild density fall-off with distance (a few times more asteroids at 2.3–2.8 au).
            let w = a < 2.8 ? 1.0 : 0.55
            if rng.unit() < w { return a }
        }
    }

    /// Heliocentric (Sun-relative) ecliptic position in km.
    public static func position(_ s: Asteroid, jd: Double, epoch: Double) -> V3 {
        let n = Kepler.gaussK / pow(s.a, 1.5)
        let M = s.m0 + n * (jd - epoch)
        let E = Self.fastE(M: M, e: s.e)
        let x = s.a * (cos(E) - s.e), y = s.a * (1 - s.e * s.e).squareRoot() * sin(E)
        return Kepler.toReference(x: x, y: y, argPeri: s.argPeri, node: s.node, incl: s.i) * Frames.au
    }

    public func positions(jd: Double) -> [V3] {
        asteroids.map { Self.position($0, jd: jd, epoch: epoch) }
    }

    /// Few-iteration Kepler solve (e ≤ 0.3 converges in 4 steps to well below a km).
    private static func fastE(M: Double, e: Double) -> Double {
        var m = fmod(M, 2 * .pi)
        if m < 0 { m += 2 * .pi }
        var E = m + e * sin(m)
        for _ in 0..<4 { E -= (E - e * sin(E) - m) / (1 - e * cos(E)) }
        return E
    }

    /// Apparent magnitude (IAU H–G, G = 0.15) seen from `camera`, both Sun-relative km.
    public static func apparentMagnitude(h: Double, asteroid p: V3, camera: V3) -> Double {
        let r = max(length(p), 1) / Frames.au
        let toCam = camera - p
        let delta = max(length(toCam), 1e-3) / Frames.au
        let cosA = dot(-p, toCam) / max(length(p) * length(toCam), 1e-12)
        let alpha = acos(min(1, max(-1, cosA)))
        let t = tan(min(alpha, 3.1) / 2)
        let g = 0.15
        let phi = (1 - g) * exp(-3.33 * pow(t, 0.63)) + g * exp(-1.87 * pow(t, 1.22))
        return h + 5 * log10(r * delta) - 2.5 * log10(max(phi, 1e-6))
    }

    /// 0 (invisible) … 1 (fully drawn), smooth in magnitude.
    public static func visibility(magnitude m: Double) -> Double {
        let x = (limitMagnitude - m) / (limitMagnitude - fullMagnitude)
        let c = min(1, max(0, x))
        return c * c * (3 - 2 * c)
    }

    /// Point brightness (like the bright-star catalogue, one step deeper) times the fade.
    public static func brightness(magnitude m: Double) -> Double {
        min(1, max(0.2, 0.3 + (fullMagnitude - m) * 0.16)) * visibility(magnitude: m)
    }

    /// Radius (screen points) of an unresolved asteroid's star-like dot.
    public static func pointRadius(magnitude m: Double) -> Double {
        0.8 + min(1.2, max(0, (fullMagnitude + 0.5 - m) * 0.25))
    }

    /// Indices of asteroids with any visibility from `camera` (Sun-relative km), with their
    /// apparent magnitude. `positions` are Sun-relative km.
    public func visible(positions: [V3], camera: V3) -> [(index: Int, magnitude: Double)] {
        var out: [(Int, Double)] = []
        for (k, s) in asteroids.enumerated() {
            let d = positions[k] - camera
            if length_squared(d) > s.maxVisibleKm * s.maxVisibleKm { continue }
            let m = Self.apparentMagnitude(h: s.h, asteroid: positions[k], camera: camera)
            if m < Self.limitMagnitude { out.append((k, m)) }
        }
        return out
    }
}

/// Small deterministic generator so the belt looks the same every launch.
public struct SplitMix64: Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// Uniform in [0, 1).
    public mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

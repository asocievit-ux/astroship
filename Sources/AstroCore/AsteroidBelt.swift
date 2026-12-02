import Foundation
import simd

/// The main asteroid belt: real orbital distribution (a 2.1–3.3 au with the Kirkwood gaps,
/// e ≲ 0.3, i Rayleigh ~8°), real-size distribution (8–300 km, N(>D) ∝ D⁻²) and albedos.
/// The renderer draws every asteroid as a small fixed-size dot (a minimum screen size so the
/// belt reads as a clear dotted ring from the overview and from mid distances), larger
/// asteroids slightly bigger. It never fades out with distance.
public struct AsteroidBelt: Sendable {
    public struct Asteroid: Sendable {
        public var a: Double, e: Double, i: Double, node: Double, argPeri: Double, m0: Double
        public var diameterKm: Double
        public var albedo: Double
    }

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
            asteroids.append(Asteroid(a: a, e: e, i: i, node: rng.unit() * 2 * .pi,
                                      argPeri: rng.unit() * 2 * .pi, m0: rng.unit() * 2 * .pi,
                                      diameterKm: d, albedo: p))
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

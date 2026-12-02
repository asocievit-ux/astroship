import Foundation
import simd

/// The drawn orbit of one body: its closed osculating ellipse at a given date, computed in
/// Double in the parent frame (heliocentric for Sun-orbiting bodies, planetocentric for moons).
///
/// Vertices are evenly spaced in eccentric anomaly and vertex 0 is exactly the body's current
/// position, so the body always sits on the line and the ring closes on itself.
/// There is no camera-dependent tessellation: the renderer draws the ring relative to a
/// floating origin near the camera, which keeps the Float32 vertices precise.
public struct OrbitEllipse: Equatable, Sendable {
    /// Semi-major axis (km) and eccentricity (0 ≤ e < 1).
    public var a: Double
    public var e: Double
    /// Unit vectors in the orbital plane: toward perihelion, and 90° ahead in the direction of motion.
    public var p: V3
    public var q: V3
    /// Eccentric anomaly of the body at the ellipse's date (radians).
    public var anomaly: Double
    /// Constant shift applied to every point (km). Earth's ellipse is the Earth–Moon barycentre's
    /// shifted to the Earth; for everything else it only absorbs rounding so vertex 0 is exact.
    public var offset: V3

    public var semiMinor: Double { a * (1 - e * e).squareRoot() }

    /// Point at eccentric anomaly `E` (parent frame, km).
    public func point(eccentricAnomaly E: Double) -> V3 {
        p * (a * (cos(E) - e)) + q * (semiMinor * sin(E)) + offset
    }

    /// `count` vertices evenly spaced in eccentric anomaly, starting at the body.
    public func points(count: Int) -> [V3] {
        let n = max(count, 3)
        let step = 2 * Double.pi / Double(n)
        return (0..<n).map { point(eccentricAnomaly: anomaly + step * Double($0)) }
    }
}

public enum OrbitPath {
    /// Gravitational parameter of the Earth + Moon (km³/s²), for the Moon's osculating ellipse.
    static let muEarthMoon = 398_600.4418 + 4_902.8001

    /// Closed osculating ellipse for `id` at `jd`, or nil for the Sun.
    public static func ellipse(_ id: BodyID, jd: Double) -> OrbitEllipse? {
        var el: OrbitEllipse
        switch Catalog.body(id).orbit {
        case .none:
            return nil
        case .planet(let pl):
            el = planetEllipse(pl, jd: jd)
        case .earth:
            el = planetEllipse(.emb, jd: jd)
        case .heliocentric(let o):
            let n = Kepler.gaussK / pow(o.a, 1.5)
            let E = Kepler.eccentricAnomaly(M: n * (jd - o.tp), e: o.e)
            el = ellipse(aKm: o.a * Frames.au, e: o.e, argPeri: rad(o.argPeri), node: rad(o.node),
                         incl: rad(o.i), anomaly: E)
        case .satellite(let s):
            let th = 2 * .pi * (jd - SatelliteElements.fitEpoch) / s.periodDays
            el = OrbitEllipse(a: s.aKm, e: 0, p: s.x0, q: cross(s.pole, s.x0), anomaly: th, offset: .zero)
        case .moon:
            // ELP is not a Kepler orbit: take the osculating ellipse of its state vector.
            let h = 0.01
            let r = Ephemeris.relativeToParent(id, jd: jd)
            let v = (Ephemeris.relativeToParent(id, jd: jd + h) - Ephemeris.relativeToParent(id, jd: jd - h))
                / (2 * h * 86_400)
            el = osculating(r: r, v: v, mu: muEarthMoon)
        }
        // Vertex 0 must be the body itself (Earth: the EMB ellipse shifted onto the Earth).
        let body = Ephemeris.relativeToParent(id, jd: jd)
        el.offset = body - el.point(eccentricAnomaly: el.anomaly) + el.offset
        return el
    }

    /// Evenly spaced vertices of the drawn orbit (parent frame, km); vertex 0 is the body.
    public static func polyline(_ id: BodyID, jd: Double, count: Int? = nil) -> [V3] {
        guard let el = ellipse(id, jd: jd) else { return [] }
        return el.points(count: count ?? sampleCount(id, eccentricity: el.e, detailed: true))
    }

    /// Vertex count: dense rings when the camera is near the orbit, light ones from afar.
    /// Eccentric orbits get more points (a/b) so the perihelion bend stays round.
    public static func sampleCount(_ id: BodyID, eccentricity e: Double, detailed: Bool) -> Int {
        let base: Double
        switch Catalog.body(id).kind {
        case .moon: base = detailed ? 512 : 256
        default: base = detailed ? 2048 : 512
        }
        let aOverB = 1 / max(1 - e * e, 1e-6).squareRoot()
        return Int(min(4096, (base * aOverB).rounded(.up)))
    }

    static func planetEllipse(_ pl: PlanetTheory.Planet, jd: Double) -> OrbitEllipse {
        let el = PlanetTheory.elements(pl, jd: jd)
        let E = Kepler.eccentricAnomaly(M: rad(el.M), e: el.e)
        return ellipse(aKm: el.a * Frames.au, e: el.e, argPeri: rad(el.w), node: rad(el.node),
                       incl: rad(el.i), anomaly: E)
    }

    static func ellipse(aKm: Double, e: Double, argPeri: Double, node: Double, incl: Double,
                        anomaly: Double) -> OrbitEllipse {
        let p = Kepler.toReference(x: 1, y: 0, argPeri: argPeri, node: node, incl: incl)
        let q = Kepler.toReference(x: 0, y: 1, argPeri: argPeri, node: node, incl: incl)
        return OrbitEllipse(a: aKm, e: e, p: p, q: q, anomaly: anomaly, offset: .zero)
    }

    /// Osculating ellipse of position `r` (km) and velocity `v` (km/s) around `mu` (km³/s²).
    public static func osculating(r: V3, v: V3, mu: Double) -> OrbitEllipse {
        let rl = max(length(r), 1e-9)
        let hVec = cross(r, v)
        let hl = max(length(hVec), 1e-12)
        let eVec = cross(v, hVec) / mu - r / rl
        let a = 1 / max(2 / rl - length_squared(v) / mu, 1e-15)
        let e = min(length(eVec), 0.99)
        let p = e > 1e-8 ? eVec / length(eVec) : r / rl
        let q = normalize(cross(hVec / hl, p))
        let nu = atan2(dot(r, q), dot(r, p))
        let E = 2 * atan2((1 - e).squareRoot() * sin(nu / 2), (1 + e).squareRoot() * cos(nu / 2))
        return OrbitEllipse(a: a, e: e, p: p, q: q, anomaly: E, offset: .zero)
    }
}

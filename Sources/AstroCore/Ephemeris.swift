import Foundation
import simd

/// Heliocentric ecliptic J2000 positions (km) for every catalogue body at one instant.
public struct EphemerisState: Sendable {
    public let jd: Double
    public let positions: [V3]
    public subscript(_ id: BodyID) -> V3 { positions[id.rawValue] }
}

public enum Ephemeris {
    public static func state(jd: Double) -> EphemerisState {
        var p = [V3](repeating: .zero, count: BodyID.allCases.count)
        let emb = PlanetTheory.position(.emb, jd: jd)
        let moonGeo = LunarTheory.geocentric(jd: jd)
        let earth = emb - moonGeo / (1 + LunarTheory.earthMoonMassRatio)
        for body in Catalog.all {
            switch body.orbit {
            case .none: p[body.id.rawValue] = .zero
            case .planet(let pl): p[body.id.rawValue] = PlanetTheory.position(pl, jd: jd)
            case .earth: p[body.id.rawValue] = earth
            case .moon: p[body.id.rawValue] = earth + moonGeo
            case .heliocentric(let o): p[body.id.rawValue] = o.position(jd: jd)
            case .satellite: break
            }
        }
        // Satellites after their parents are known.
        for body in Catalog.all {
            if case .satellite(let s) = body.orbit, let parent = body.parent {
                p[body.id.rawValue] = p[parent.rawValue] + s.position(jd: jd)
            }
        }
        return EphemerisState(jd: jd, positions: p)
    }

    /// Single body, heliocentric km.
    public static func position(_ id: BodyID, jd: Double) -> V3 {
        let body = Catalog.body(id)
        switch body.orbit {
        case .none: return .zero
        case .planet(let pl): return PlanetTheory.position(pl, jd: jd)
        case .earth, .moon:
            let emb = PlanetTheory.position(.emb, jd: jd)
            let m = LunarTheory.geocentric(jd: jd)
            let e = emb - m / (1 + LunarTheory.earthMoonMassRatio)
            return id == .earth ? e : e + m
        case .heliocentric(let o): return o.position(jd: jd)
        case .satellite(let s): return position(body.parent ?? .sun, jd: jd) + s.position(jd: jd)
        }
    }

    /// Position relative to the parent (planetocentric for moons, heliocentric otherwise).
    public static func relativeToParent(_ id: BodyID, jd: Double) -> V3 {
        let body = Catalog.body(id)
        switch body.orbit {
        case .moon: return LunarTheory.geocentric(jd: jd)
        case .satellite(let s): return s.position(jd: jd)
        default: return position(id, jd: jd)
        }
    }

    /// Body-fixed frame (x prime meridian, z north) to ecliptic. Tidally locked moons face their planet.
    public static func orientation(_ id: BodyID, state: EphemerisState) -> Mat3 {
        let body = Catalog.body(id)
        if body.tidallyLocked, let parent = body.parent {
            let toParent = normalize(state[parent] - state[id])
            var pole = V3(0, 0, 1)
            if case .satellite(let s) = body.orbit { pole = s.pole }
            let x = normalize(toParent - pole * dot(toParent, pole))
            let y = cross(pole, x)
            // columns x, y, z  -> rows of the transpose
            return Mat3(x, y, pole).transposed
        }
        return body.rotation.bodyToEcliptic(jd: state.jd)
    }

    /// Orbit polyline for display: heliocentric for Sun-orbiting bodies, planetocentric for moons (km).
    /// Samples the same `relativeToParent` used to place the body, over one period, with index 0
    /// equal to the current position so the body sits on the drawn path at `jd`.
    public static func orbitPolyline(_ id: BodyID, jd: Double, count: Int = 720) -> [V3] {
        switch Catalog.body(id).orbit {
        case .none: return []
        default:
            let period = Catalog.periodDays(id, jd: jd) ?? 365.25
            let n = max(count, 3)
            return (0..<n).map { k in
                relativeToParent(id, jd: jd + period * Double(k) / Double(n))
            }
        }
    }

    /// Camera-aware orbit tessellation in the parent frame (km), returned as a closed ring
    /// (first vertex is not repeated). Chords whose midpoint error or span is large at the
    /// camera, or that pass close to the camera, are subdivided, so a close-up stays a
    /// smooth curve without a heavy per-frame ribbon mesh. Cap `maxCount` to stay light.
    public static func orbitPolylineAdaptive(_ id: BodyID, jd: Double, cameraParentKm: V3,
                                             maxAngle: Double = 0.0024,
                                             minCount: Int = 256, maxCount: Int = 1600) -> [V3] {
        switch Catalog.body(id).orbit {
        case .none: return []
        default:
            let period = Catalog.periodDays(id, jd: jd) ?? 365.25
            var cache: [Double: V3] = [:]
            func pt(_ f: Double) -> V3 {
                var x = f
                x -= x.rounded(.down)
                if x < 0 { x += 1 }
                if x >= 1 { x -= 1 }
                if let p = cache[x] { return p }
                let p = relativeToParent(id, jd: jd + period * x)
                cache[x] = p
                return p
            }
            let n0 = max(minCount, 8)
            var fracs: [Double] = (0..<n0).map { Double($0) / Double(n0) }
            // Split the worst screen-angle chord first so a close-up of a huge orbit
            // (Saturn, Neptune) cannot burn the point budget on the first arc and
            // leave a sharp V on the far side of the near region.
            let target = maxAngle * 8   // ~0.019 rad
            func score(_ i: Int) -> Double {
                let f0 = fracs[i]
                let f1 = (i + 1 < fracs.count) ? fracs[i + 1] : 1
                let p0 = pt(f0), p1 = pt(f1)
                let midF = f0 + 0.5 * (f1 - f0)
                let pMid = pt(midF)
                let camDist = max(length(cameraParentKm - pMid), 1)
                let span = length(p1 - p0)
                let close = closestApproach(p0, p1, cameraParentKm)
                let ang = span / max(close, 1)
                if close > 4e7 && ang < target * 4 { return 0 }
                return ang
            }
            while fracs.count < maxCount {
                var bestI = 0, best = 0.0
                for i in 0..<fracs.count {
                    let s = score(i)
                    if s > best { best = s; bestI = i }
                }
                if best < target { break }
                let f0 = fracs[bestI]
                let f1 = (bestI + 1 < fracs.count) ? fracs[bestI + 1] : 1
                fracs.insert(f0 + 0.5 * (f1 - f0), at: bestI + 1)
            }
            return fracs.map(pt)
        }
    }

    /// Distance from `cam` to the closest point on segment `a`–`b` (km).
    public static func closestApproach(_ a: V3, _ b: V3, _ cam: V3) -> Double {
        let ab = b - a
        let l2 = length_squared(ab)
        if l2 < 1e-12 { return length(a - cam) }
        let t = min(1, max(0, dot(cam - a, ab) / l2))
        return length(a + ab * t - cam)
    }
}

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

    /// Closed parent-relative point on the osculating orbit at `jd` (km).
    /// Fraction 0 (and 1) equals `relativeToParent(id, jd)` so the body sits on the path.
    /// Planets and Earth use elements frozen at `jd` (mean anomaly advanced by `fraction`),
    /// not a time-step of `periodDays` — the JPL rates make that time-sampled path miss
    /// the starting point by ~1e6 km (Saturn) to ~1.8e7 km (Neptune), which showed up as a
    /// sharp V right at the body and could not be split away in parameter space.
    public static func orbitSample(_ id: BodyID, jd: Double, fraction: Double) -> V3 {
        var f = fraction
        f -= f.rounded(.down)
        if f < 0 { f += 1 }
        if f >= 1 { f -= 1 }
        switch Catalog.body(id).orbit {
        case .none:
            return .zero
        case .planet(let p):
            return frozenPlanet(p, jd: jd, fraction: f)
        case .earth:
            let offset = LunarTheory.geocentric(jd: jd) / (1 + LunarTheory.earthMoonMassRatio)
            return frozenPlanet(.emb, jd: jd, fraction: f) - offset
        case .moon:
            let period = Catalog.periodDays(id, jd: jd) ?? 27.321661
            return closedTimeSample(id, jd: jd, fraction: f, period: period)
        case .satellite(let s):
            return s.position(jd: jd + s.periodDays * f)
        case .heliocentric(let o):
            return o.position(jd: jd + o.periodDays * f)
        }
    }

    private static func frozenPlanet(_ p: PlanetTheory.Planet, jd: Double, fraction: Double) -> V3 {
        let el = PlanetTheory.elements(p, jd: jd)
        let (x, y) = Kepler.planePosition(a: el.a, e: el.e, M: rad(el.M) + 2 * .pi * fraction)
        return Kepler.toReference(x: x, y: y, argPeri: rad(el.w), node: rad(el.node), incl: rad(el.i)) * Frames.au
    }

    /// ELP (and any other non-frozen theory) may not close after one catalogue period.
    /// Subtract the residual linearly so fraction 1 returns to the starting point.
    private static func closedTimeSample(_ id: BodyID, jd: Double, fraction f: Double, period: Double) -> V3 {
        let p0 = relativeToParent(id, jd: jd)
        if f <= 0 { return p0 }
        let p = relativeToParent(id, jd: jd + period * f)
        let pEnd = relativeToParent(id, jd: jd + period)
        return p - (pEnd - p0) * f
    }

    /// Orbit polyline for display: heliocentric for Sun-orbiting bodies, planetocentric for moons (km).
    /// Samples the closed osculating path at `jd`, with index 0 equal to the current position
    /// so the body sits on the drawn path.
    public static func orbitPolyline(_ id: BodyID, jd: Double, count: Int = 720) -> [V3] {
        switch Catalog.body(id).orbit {
        case .none: return []
        default:
            let n = max(count, 3)
            return (0..<n).map { k in
                orbitSample(id, jd: jd, fraction: Double(k) / Double(n))
            }
        }
    }

    /// Camera-aware orbit tessellation in the parent frame (km), returned as a closed ring
    /// (first vertex is not repeated). Chords whose midpoint error or span is large at the
    /// camera, or that pass close to the camera, are subdivided, so a close-up stays a
    /// smooth curve without a heavy per-frame ribbon mesh. Cap `maxCount` to stay light.
    public static func orbitPolylineAdaptive(_ id: BodyID, jd: Double, cameraParentKm: V3,
                                             maxAngle: Double = 0.0024,
                                             minCount: Int = 256, maxCount: Int = 3200) -> [V3] {
        switch Catalog.body(id).orbit {
        case .none: return []
        default:
            var cache: [Double: V3] = [:]
            func pt(_ f: Double) -> V3 {
                var x = f
                x -= x.rounded(.down)
                if x < 0 { x += 1 }
                if x >= 1 { x -= 1 }
                if let p = cache[x] { return p }
                let p = orbitSample(id, jd: jd, fraction: x)
                cache[x] = p
                return p
            }
            let n0 = max(minCount, 8)
            var fracs: [Double] = (0..<n0).map { Double($0) / Double(n0) }
            var fC = 0.0, camD = Double.infinity
            for i in 0..<n0 {
                let f0 = fracs[i]
                let f1 = (i + 1 < n0) ? fracs[i + 1] : 1
                let p0 = pt(f0), p1 = pt(f1 >= 1 ? 0 : f1)
                let ab = p1 - p0
                let l2 = length_squared(ab)
                let t = l2 < 1e-12 ? 0.0 : min(1, max(0, dot(cameraParentKm - p0, ab) / l2))
                let d = length(cameraParentKm - (p0 + ab * t))
                if d < camD {
                    camD = d
                    var f = f0 + t * (f1 - f0)
                    f -= f.rounded(.down)
                    if f < 0 { f += 1 }
                    if f >= 1 { f -= 1 }
                    fC = f
                }
            }
            camD = max(camD, 1)
            let radius = max(length(pt(fC)), 1)
            // Far from the path the coarse ring is already a smooth curve on screen.
            // Only add a dense window when the camera is close enough for long chords
            // to read as corners or a zigzag.
            if camD < 0.2 * radius, maxCount > n0 {
                func addWindow(halfKm: Double, spacingKm: Double, cap: Int) {
                    guard cap > 0, halfKm > 0, spacingKm > 0 else { return }
                    let halfF = min(0.45, halfKm / (2 * .pi * radius))
                    let nWin = min(cap, max(16, Int((2 * halfKm) / spacingKm)))
                    for k in 0..<nWin {
                        var f = fC - halfF + (2 * halfF) * (Double(k) + 0.5) / Double(nWin)
                        f -= f.rounded(.down)
                        if f < 0 { f += 1 }
                        if f >= 1 { f -= 1 }
                        fracs.append(f)
                    }
                }
                // Leave a reserve so gap chords next to the window can still be split.
                let splitReserve = min(400, max(0, (maxCount - n0) / 5))
                let budget = max(maxCount - n0 - splitReserve, 0)
                let inner = max(camD * 20, 8.0e5)
                let innerN = min(max(Int(Double(budget) * 0.75), 16), budget)
                addWindow(halfKm: inner, spacingKm: max(camD * 0.01, 250), cap: innerN)
                addWindow(halfKm: max(camD * 80, 8.0e6), spacingKm: max(camD * 0.04, 800), cap: budget - innerN)
                fracs.sort()
                var uniq: [Double] = []
                uniq.reserveCapacity(fracs.count)
                for f in fracs {
                    if let last = uniq.last {
                        let d = abs(f - last)
                        if d < 1e-12 || abs(d - 1) < 1e-12 { continue }
                    }
                    uniq.append(f)
                }
                fracs = uniq
            }
            // Split any leftover chord that still passes close to the camera
            // (the window can leave a gap to the next coarse vertex).
            var blocked = Set<Int>()
            while fracs.count < maxCount {
                fracs.sort()
                var bestI = -1, bestAng = 0.0
                let n = fracs.count
                for i in 0..<n {
                    if blocked.contains(i) { continue }
                    let f0 = fracs[i]
                    let f1 = (i + 1 < n) ? fracs[i + 1] : fracs[0] + 1
                    let p0 = pt(f0), p1 = pt(f1 >= 1 ? f1 - 1 : f1)
                    let close = closestApproach(p0, p1, cameraParentKm)
                    if close > 8e6 { continue }
                    let ang = length(p1 - p0) / max(close, 1)
                    if ang > bestAng { bestAng = ang; bestI = i }
                }
                if bestI < 0 || bestAng < 0.03 { break }
                let f0 = fracs[bestI]
                let f1 = (bestI + 1 < fracs.count) ? fracs[bestI + 1] : fracs[0] + 1
                func wrap(_ x: Double) -> Double {
                    var f = x
                    f -= f.rounded(.down)
                    if f < 0 { f += 1 }
                    if f >= 1 { f -= 1 }
                    return f
                }
                func exists(_ f: Double) -> Bool { fracs.contains { abs($0 - f) < 1e-12 } }
                var mid = wrap(f0 + 0.5 * (f1 - f0))
                if exists(mid) { mid = wrap(f0 + 0.25 * (f1 - f0)) }
                if exists(mid) { mid = wrap(f0 + 0.75 * (f1 - f0)) }
                if exists(mid) { mid = wrap(f0 + (1.0 / 3.0) * (f1 - f0)) }
                if exists(mid) {
                    blocked.insert(bestI)
                    continue
                }
                let idx = fracs.firstIndex { $0 > mid } ?? fracs.count
                fracs.insert(mid, at: idx)
                blocked.removeAll()   // indices shifted; re-evaluate
            }
            fracs.sort()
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

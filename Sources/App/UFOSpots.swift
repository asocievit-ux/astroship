import Foundation
import simd
import AstroCore

/// Named UFO-mode destinations. Positions are deterministic in wall-clock time plus
/// the current ephemeris so the camera, the nodes, and the picker list stay in agreement.
enum UFOSpot: String, CaseIterable, Identifiable {
    case cydonia
    case moonBase
    case apollo
    case phobosMonolith
    case blackKnight
    case saturnObject
    case sunAnomalies
    case oumuamua
    case sts75
    case issLights
    case ticTac
    case phoenix
    case wow
    case tabby

    var id: String { rawValue }
    var localizedName: String { L("ufo.spot.\(rawValue)") }

    var focus: BodyID {
        switch self {
        case .cydonia: return .mars
        case .moonBase, .apollo: return .moon
        case .phobosMonolith: return .phobos
        case .blackKnight, .sts75, .issLights, .ticTac, .phoenix, .wow: return .earth
        case .saturnObject: return .saturn
        case .sunAnomalies, .oumuamua, .tabby: return .sun
        }
    }
}

enum UFOSpots {

    // MARK: Public camera

    /// Arrival pose for a picker-style straight ease-out flight. `pinned` parks moving
    /// objects on the camera-facing side so the feature is in frame when you arrive.
    static func pose(_ spot: UFOSpot, now: CFTimeInterval, state st: EphemerisState,
                     pinned: Bool = true) -> CameraPose {
        switch spot {
        case .cydonia:
            return cydoniaPose(state: st)
        case .moonBase:
            return surfacePose(id: .moon, lat: -15.0, lonEast: 178.0, altitude: 1.8, state: st,
                               oblique: true)
        case .phobosMonolith:
            return surfacePose(id: .phobos, lat: 7.4, lonEast: -159.6, altitude: 0.22, state: st,
                               oblique: true)
        case .apollo:
            return clusterPose(center: apolloCenter(now: now, st: st, pinned: pinned),
                               focus: st[.moon], sun: st[.sun], distance: 0.8, side: 0.25)
        case .blackKnight:
            let p = blackKnight(now: now, st: st)
            let earth = st[.earth]
            let sep = p - earth
            var side = cross(sep, st[.sun] - earth)
            if length(side) < 1e-8 { side = cross(sep, V3(0, 0, 1)) }
            if length(side) < 1e-8 { side = V3(1, 0, 0) }
            side = normalize(side)
            // Sit just outside the object, Earth filling the background, sun glinting on the foil.
            let cam = p + normalize(sep) * 0.08 + side * 0.10 + normalize(st[.sun] - p) * 0.05
            return CameraPose(position: cam, lookAt: p, up: V3(0, 0, 1))
        case .saturnObject:
            let p = saturnObject(now: now, st: st)
            return clusterPose(center: p, focus: st[.saturn], sun: st[.sun], distance: 80, side: 28)
        case .sunAnomalies:
            let L = siphonLayout(st: st, index: 0)
            return CameraPose(position: L.camera, lookAt: L.lookAt, up: L.up)
        case .oumuamua:
            let (p, axis) = oumuamua(now: now, pinned: pinned)
            let sun = st[.sun]
            var side = perp(axis, p - sun)
            if length(side) < 1e-8 { side = perp(axis, V3(0, 0, 1)) }
            let cam = p + normalize(side) * 1.15 + normalize(axis) * 0.18 + normalize(p - sun) * 0.15
            return CameraPose(position: cam, lookAt: p, up: V3(0, 0, 1))
        case .sts75:
            let c = sts75Center(now: now, st: st, pinned: pinned)
            return clusterPose(center: c, focus: st[.earth], sun: st[.sun], distance: 18, side: 6)
        case .issLights:
            let c = issLightsCenter(now: now, st: st, pinned: pinned)
            return clusterPose(center: c, focus: st[.earth], sun: st[.sun], distance: 12, side: 4)
        case .ticTac:
            let p = ticTac(now: now, st: st, pinned: pinned)
            return clusterPose(center: p, focus: st[.earth], sun: st[.sun], distance: 0.11, side: 0.04)
        case .phoenix:
            let c = phoenixCenter(now: now, st: st, pinned: pinned)
            return clusterPose(center: c, focus: st[.earth], sun: st[.sun], distance: 4, side: 1.4)
        case .wow:
            return skyPose(dir: wowDir, near: st[.earth], sun: st[.sun], sideKm: Catalog.body(.earth).radiusKm * 3.2)
        case .tabby:
            return skyPose(dir: tabbyDir, near: st[.sun], sun: st[.sun], sideKm: 2.4e7)
        }
    }

    // MARK: Shared directions / lat-lon

    /// Wow! signal, χ Sagittarii region, J2000.
    static let wowDir: V3 = Frames.eqToEcl * Frames.equatorial(raDeg: 291.375, decDeg: -26.95)
    /// Tabby's Star (KIC 8462852), J2000.
    static let tabbyDir: V3 = Frames.eqToEcl * Frames.equatorial(raDeg: 301.564, decDeg: 44.457)

    /// Body-fixed point: east-positive longitude, km from the centre (on the ellipsoidal surface + altitude).
    static func localSurface(id: BodyID, lat: Double, lonEast: Double, altitude: Double = 0) -> V3 {
        let b = Catalog.body(id)
        let la = rad(lat), lo = rad(lonEast)
        let dir = V3(cos(la) * cos(lo), cos(la) * sin(lo), sin(la))
        let r = V3(b.shape.x, b.shape.y, b.shape.z) * b.radiusKm
        let p = V3(r.x * dir.x, r.y * dir.y, r.z * dir.z)
        let n = outwardNormal(id: id, local: p)
        return p + n * altitude
    }

    static func outwardNormal(id: BodyID, local p: V3) -> V3 {
        let b = Catalog.body(id)
        let r = V3(b.shape.x, b.shape.y, b.shape.z) * b.radiusKm
        let n = V3(p.x / max(r.x * r.x, 1e-6), p.y / max(r.y * r.y, 1e-6), p.z / max(r.z * r.z, 1e-6))
        let L = length(n)
        return L > 1e-12 ? n / L : V3(0, 0, 1)
    }

    // MARK: Live object positions (also used by UFOField)

    static func blackKnight(now: CFTimeInterval, st: EphemerisState) -> V3 {
        let R = Ephemeris.orientation(.earth, state: st)
        let pole = R * V3(0, 0, 1)
        var eq = R * V3(1, 0, 0)
        eq = eq - pole * dot(eq, pole)
        if length(eq) < 1e-8 { eq = V3(1, 0, 0) } else { eq = normalize(eq) }
        let a = Catalog.body(.earth).radiusKm + 3_200
        let th = now * (2 * .pi / 7_200)
        return st[.earth] + (eq * cos(th) + pole * sin(th)) * a
    }

    static func saturnObject(now: CFTimeInterval, st: EphemerisState) -> V3 {
        let R = Ephemeris.orientation(.saturn, state: st)
        let th = now * 0.012
        let rad = 148_500.0
        return st[.saturn] + R * V3(cos(th) * rad, sin(th) * rad, 2_200)
    }

    static func saturnAxis(now: CFTimeInterval, st: EphemerisState) -> V3 {
        let R = Ephemeris.orientation(.saturn, state: st)
        let th = now * 0.012
        return normalize(R * V3(-sin(th), cos(th), 0))
    }

    static func oumuamua(now: CFTimeInterval, pinned: Bool) -> (V3, V3) {
        let q = 0.255 * Frames.au
        let e = 1.20
        let cycle = 52.0
        var phase = now.truncatingRemainder(dividingBy: cycle)
        if phase < 0 { phase += cycle }
        if pinned { phase = 18 }
        let u = (phase - 12) / 22            // −0.55 … 1 around perihelion
        let theta = max(-2.0, min(2.0, u * 1.55))
        let r = q * (1 + e) / (1 + e * cos(theta))
        let peri = normalize(V3(0.72, 0.48, 0.16))
        let bhat = normalize(cross(peri, V3(0, 0, 1)))
        let pos = peri * (r * cos(theta)) + bhat * (r * sin(theta))
        let axis = normalize(-peri * sin(theta) + bhat * cos(theta))
        return (pos, axis)
    }

    static func sohoSphere(now: CFTimeInterval, st: EphemerisState, cam: V3) -> V3 {
        return sunOffset(st: st, cam: cam, az: 0.42, el: 0.18, radii: 3.6, spin: now * 0.03)
    }

    static func sohoCube(now: CFTimeInterval, st: EphemerisState, cam: V3) -> V3 {
        return sunOffset(st: st, cam: cam, az: -0.38, el: 0.34, radii: 4.4, spin: now * 0.02)
    }

    static func siphonPos(now: CFTimeInterval, st: EphemerisState, cam: V3, index: Int) -> V3 {
        let az = index == 0 ? 0.12 : -0.55
        return sunOffset(st: st, cam: cam, az: az, el: 0.46 + Double(index) * 0.12,
                         radii: 2.8 + Double(index) * 1.1, spin: now * 0.04)
    }

    static func ticTac(now: CFTimeInterval, st: EphemerisState, pinned: Bool) -> V3 {
        let earth = st[.earth]
        let R = Ephemeris.orientation(.earth, state: st)
        let a = Catalog.body(.earth).radiusKm + 1_800
        let th = pinned ? 0.7 : now * 0.11
        // Keep a circular altitude so the camera is never driven into the Earth.
        var off = V3(cos(th), sin(th) * 0.4, sin(th * 0.7) * 0.55)
        off = normalize(off) * a
        return earth + R * off
    }

    static func apolloCenter(now: CFTimeInterval, st: EphemerisState, pinned: Bool) -> V3 {
        let moon = st[.moon]
        let toSun = st[.sun] - moon
        var right = cross(toSun, V3(0, 0, 1))
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        let up = normalize(cross(right, toSun))
        let t = pinned ? 0.4 : now * 0.07
        return moon + right * (220 * cos(t)) + up * (160 * sin(t)) + normalize(toSun) * 80
    }

    static func sts75Center(now: CFTimeInterval, st: EphemerisState, pinned: Bool) -> V3 {
        return earthOrbitPoint(st: st, altitude: 1_100, angle: pinned ? 0.9 : now * 0.08, incl: 0.6)
    }

    static func issLightsCenter(now: CFTimeInterval, st: EphemerisState, pinned: Bool) -> V3 {
        return earthOrbitPoint(st: st, altitude: 420, angle: pinned ? 1.4 : now * 0.13, incl: 0.9)
    }

    static func phoenixCenter(now: CFTimeInterval, st: EphemerisState, pinned: Bool) -> V3 {
        return earthOrbitPoint(st: st, altitude: 85, angle: pinned ? 2.1 : now * 0.045, incl: 0.55)
    }

    static func earthOrbitPoint(st: EphemerisState, altitude: Double, angle: Double, incl: Double) -> V3 {
        let R = Ephemeris.orientation(.earth, state: st)
        let a = Catalog.body(.earth).radiusKm + altitude
        let p = V3(cos(angle) * a, sin(angle) * a * cos(incl), sin(angle) * a * sin(incl))
        return st[.earth] + R * p
    }

    static func tabbyBrightness(now: CFTimeInterval) -> Double {
        // Irregular dips: mostly bright, then a sudden stepwise fade, then a recovery.
        let cyc = now.truncatingRemainder(dividingBy: 11.0)
        let p = cyc < 0 ? cyc + 11 : cyc
        if p < 6.2 { return 1 }
        if p < 6.7 { return 1 - 0.75 * ((p - 6.2) / 0.5) }
        if p < 8.1 { return 0.22 + 0.08 * sin(p * 9) }
        if p < 9.0 { return 0.25 + 0.75 * ((p - 8.1) / 0.9) }
        return 1
    }

    static func wowPulse(now: CFTimeInterval) -> Double {
        let cyc = now.truncatingRemainder(dividingBy: 9.0)
        let p = cyc < 0 ? cyc + 9 : cyc
        if p < 5.5 { return 0.05 }
        let u = (p - 5.5) / 1.4
        return u < 1 ? sin(u * .pi) : 0.05
    }

    // MARK: Camera helpers

    private static func surfacePose(id: BodyID, lat: Double, lonEast: Double, altitude: Double,
                                    state st: EphemerisState, oblique: Bool = false) -> CameraPose {
        let R = Ephemeris.orientation(id, state: st)
        let local = localSurface(id: id, lat: lat, lonEast: lonEast, altitude: 0)
        let nLocal = outwardNormal(id: id, local: local)
        let p = st[id] + R * local
        let n = R * nLocal
        let sunDir = normalize(st[.sun] - p)
        // Prefer a sunlit, slightly oblique view so relief and modules read as 3D.
        var view = n
        if oblique {
            var sunH = sunDir - n * dot(sunDir, n)
            if length(sunH) < 1e-8 { sunH = R * V3(1, 0, 0) } else { sunH = normalize(sunH) }
            // ~50° elevation (~40° from nadir) on the sunlit side — close enough to
            // read a small landform, high enough not to look over a tiny moon's horizon.
            view = normalize(-sunH * 0.55 + n * 0.84)
        } else if dot(n, sunDir) > 0.05 {
            view = normalize(n * 0.92 + sunDir * 0.18)
        } else {
            view = normalize(n * 0.75 + sunDir * 0.40)
        }
        let cam = p + normalize(view) * altitude
        let up = length(n) > 1e-8 ? n : R * V3(0, 0, 1)
        return CameraPose(position: cam, lookAt: p + n * 0.04, up: up)
    }

    /// Nearly-overhead, slightly sunward oblique — Viking 035A72-like. Low sun is
    /// at the side of the frame so the sockets, nose and mouth read from shadows.
    private static func cydoniaPose(state st: EphemerisState) -> CameraPose {
        let R = Ephemeris.orientation(.mars, state: st)
        let local = localSurface(id: .mars, lat: 40.75, lonEast: -9.46, altitude: 0)
        let nLocal = outwardNormal(id: .mars, local: local)
        let p = st[.mars] + R * local
        let n = R * nLocal
        let sunDir = normalize(st[.sun] - p)
        var sunH = sunDir - n * dot(sunDir, n)
        if length(sunH) < 1e-8 {
            var east = cross(R * V3(0, 0, 1), n)
            if length(east) < 1e-8 { east = V3(1, 0, 0) }
            sunH = normalize(east)
        } else {
            sunH = normalize(sunH)
        }
        var side = cross(n, sunH)
        if length(side) < 1e-8 { side = V3(1, 0, 0) }
        side = normalize(side)
        // ~16° from nadir toward the sun so the western scarp is lit and the
        // eastern drop casts the famous long shadow. 6.8 km frames the ~2.6 km mesa.
        let view = normalize(n * 0.96 + sunH * 0.22 + side * 0.06)
        let cam = p + view * 6.8
        return CameraPose(position: cam, lookAt: p + n * 0.12, up: n)
    }

    /// Camera a short distance from `center`, with the parent body still in the background.
    private static func clusterPose(center: V3, focus: V3, sun: V3, distance: Double, side: Double) -> CameraPose {
        let toSun = sun - center
        var right = cross(center - focus, toSun)
        if length(right) < 1e-8 { right = cross(center - focus, V3(0, 0, 1)) }
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        let back = normalize(center - focus)
        let cam = center + back * (distance * 0.25) + right * side + normalize(toSun) * (distance * 0.15)
        let from = normalize(cam - center)
        let pos = center + from * distance
        return CameraPose(position: pos, lookAt: center, up: V3(0, 0, 1))
    }

    private static func skyPose(dir: V3, near: V3, sun: V3, sideKm: Double) -> CameraPose {
        var side = cross(dir, V3(0, 0, 1))
        if length(side) < 1e-8 { side = V3(1, 0, 0) }
        side = normalize(side)
        let cam = near + side * sideKm - dir * (sideKm * 0.35)
        return CameraPose(position: cam, lookAt: cam + dir * 1e7, up: V3(0, 0, 1))
    }

    private static func sunOffset(st: EphemerisState, cam: V3, az: Double, el: Double,
                                  radii: Double, spin: Double) -> V3 {
        let sun = st[.sun]
        let r = Catalog.body(.sun).radiusKm
        var toCam = cam - sun
        if length(toCam) < 1e-8 { toCam = V3(0, 1, 0) }
        let out = normalize(toCam)
        var right = cross(out, V3(0, 0, 1))
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        let up = normalize(cross(right, out))
        let a = az + 0.08 * sin(spin)
        let e = el + 0.05 * cos(spin * 0.7)
        return sun + normalize(out * 0.35 + right * a + up * e) * (r * radii)
    }

    private static func perp(_ a: V3, _ b: V3) -> V3 {
        var p = cross(a, b)
        if length(p) < 1e-8 { p = cross(a, V3(0, 0, 1)) }
        if length(p) < 1e-8 { p = V3(1, 0, 0) }
        return normalize(p)
    }
}

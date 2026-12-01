import Foundation
import simd

/// Named camera compositions shared by launch (random, 2nd+ open) and the tour's opening shots.
/// Portrait iPhone, ~50° vertical field of view.
public enum ScenicShot: String, CaseIterable, Sendable {
    case saturnSunBand       // 1: Saturn mid, rings as a wide ellipse, Sun + belt above
    case saturnMoonClose     // 2 / tour open: Saturn cropped, rings diagonal, grey moon in front
    case uranus              // 3: Uranus centred, half-lit, faint MW lower right
    case jupiter             // 4: Jupiter close-up, ~75% width, centred
    case earthMars           // 5: Earth centred, Mars a small orange dot above, MW on the left
    case saturnTiltedMoon    // 6: Saturn globe with diagonal rings, small bright moon above
    case saturnBelowRings    // 7: slightly below the ring plane, large ring ellipse, dim globe
    case pluto               // 8: Pluto centred, MW lower-left
    case sunComet            // 9: Sun glow centre, comet with ion tail upper-left, belt diagonal
    case titan               // 10: Titan centred, terminator on the left, MW lower half
    case greyMoon            // 11: Rhea filling ~95% width, half-lit
    case saturnMoonWide      // tour: pull back — Saturn on the right, moon to its left, Sun behind
    case sunStreak           // tour: Sun as a point, ecliptic/belt edge-on as a thin diagonal streak
}

public enum ScenicFraming {
    /// The 11 compositions used for 2nd-and-later launches.
    public static let launchShots: [ScenicShot] = [
        .saturnSunBand, .saturnMoonClose, .uranus, .jupiter, .earthMars,
        .saturnTiltedMoon, .saturnBelowRings, .pluto, .sunComet, .titan, .greyMoon
    ]

    /// Opening tour shots (then the existing 42 body/belt stops follow).
    public static let tourOpening: [ScenicShot] = [
        .saturnMoonClose, .saturnMoonWide,
        .earthMars, .saturnTiltedMoon, .saturnBelowRings,
        .jupiter, .uranus, .sunStreak
    ]

    public static func pose(_ shot: ScenicShot, state: EphemerisState, drift: Double = 0) -> CameraPose {
        let k = min(max(drift, 0), 1)
        switch shot {
        case .saturnSunBand:     return saturnSunBand(state, drift: k)
        case .saturnMoonClose:   return saturnMoon(state, style: .close, drift: k)
        case .saturnMoonWide:    return saturnMoon(state, style: .wide, drift: k)
        case .uranus:            return portrait(state, body: .uranus, fill: 0.52, terminator: .right, milkyWay: .lowerRight)
        case .jupiter:           return portrait(state, body: .jupiter, fill: 0.75, terminator: .slightRight)
        case .earthMars:         return earthMars(state)
        case .saturnTiltedMoon:  return saturnTiltedMoon(state, drift: k)
        case .saturnBelowRings:  return saturnBelowRings(state)
        case .pluto:             return portrait(state, body: .pluto, fill: 0.48, terminator: .right, milkyWay: .lowerLeft)
        case .sunComet:          return sunComet(state)
        case .titan:             return portrait(state, body: .titan, fill: 0.62, terminator: .left, milkyWay: .lower)
        case .greyMoon:          return portrait(state, body: .rhea, fill: 0.95, terminator: .right)
        case .sunStreak:         return sunStreak(state, drift: k)
        }
    }

    public static func focus(of shot: ScenicShot) -> BodyID {
        switch shot {
        case .saturnSunBand, .saturnMoonClose, .saturnMoonWide, .saturnTiltedMoon, .saturnBelowRings: return .saturn
        case .uranus: return .uranus
        case .jupiter: return .jupiter
        case .earthMars: return .earth
        case .pluto: return .pluto
        case .sunComet, .sunStreak: return .sun
        case .titan: return .titan
        case .greyMoon: return .rhea
        }
    }

    // MARK: Shared helpers

    public static let fovY = rad(50)
    /// Typical portrait aspect (width / height).
    public static let portraitAspect = 9.0 / 19.5

    public static func distanceForWidthFill(radiusKm: Double, fill: Double) -> Double {
        let fovX = 2 * atan(tan(fovY / 2) * portraitAspect)
        let half = max(fovX * fill / 2, 1e-4)
        return radiusKm / tan(half)
    }

    enum Terminator { case left, right, slightRight, full }

    enum MilkyWayPlace { case none, left, lowerLeft, lowerRight, lower }

    /// A single body, centred (or slightly offset by terminator), nicely lit.
    static func portrait(_ state: EphemerisState, body id: BodyID, fill: Double,
                         terminator: Terminator, milkyWay: MilkyWayPlace = .none) -> CameraPose {
        let body = state[id]
        let sun = state[.sun]
        let r = Catalog.body(id).radiusKm
        let dist = distanceForWidthFill(radiusKm: r, fill: fill)
        let toSun = normalize(sun - body)
        let pole = poleEcliptic(id, state: state)
        var up = length(cross(toSun, pole)) > 1e-8 ? pole : V3(0, 0, 1)
        // Phase: camera sits off the Sun–body line so the requested side is dark.
        let angle: Double
        switch terminator {
        case .full: angle = 0
        case .slightRight: angle = rad(35)
        case .right: angle = rad(78)
        case .left: angle = -rad(78)
        }
        var right = cross(toSun, up)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        up = normalize(cross(right, toSun))
        // Camera on the sunward side, rotated around `up` by `angle` (positive -> sun to the left, terminator on the right).
        let inward = -toSun   // from the body, away from the sun? Wait: toSun is body→sun. Camera in front of the lit face is along toSun (between body and sun is the night... NO.
        // The lit face points toward the sun (toSun). The camera should look at the lit (or half-lit) face,
        // so the camera sits on the sunward side: position = body + toSun * dist? That would be between body and sun, looking... 
        // If cam = body + toSun * dist, cam is toward the sun from the body, looking at the body means looking away from the sun, seeing the night side. WRONG.
        // Camera should be on the opposite side of the sun, or off to the side: cam = body - toSun * dist looks from the "outside" toward the sun, seeing the fully lit face.
        // For half-lit, cam = body - rotate(toSun, angle).
        let face = normalize(-toSun * cos(angle) + right * sin(angle))
        let cam = body + face * dist
        var pose = CameraPose(position: cam, lookAt: body, up: up)
        pose = rolled(pose, milkyWay: milkyWay)
        return pose
    }

    static func poleEcliptic(_ id: BodyID, state: EphemerisState) -> V3 {
        let R = Ephemeris.orientation(id, state: state)
        return normalize(R * V3(0, 0, 1))
    }

    static func basis(forward: V3, hintUp: V3 = V3(0, 0, 1)) -> (right: V3, up: V3) {
        let f = normalize(forward)
        var up = hintUp - f * dot(hintUp, f)
        if length(up) < 1e-8 { up = V3(0, 1, 0) - f * f.y }
        up = normalize(up)
        let right = normalize(cross(f, up))
        up = normalize(cross(right, f))
        return (right, up)
    }

    /// Roll around the look axis so the Milky Way (galactic plane / centre) falls in a given region.
    static func rolled(_ pose: CameraPose, milkyWay: MilkyWayPlace) -> CameraPose {
        guard milkyWay != .none else { return pose }
        // Galactic centre, ecliptic J2000 (IAU).
        let gc = Frames.eqToEcl * Frames.equatorial(raDeg: 266.4051, decDeg: -28.9362)
        let f = pose.forward
        let (right0, up0) = basis(forward: f, hintUp: pose.up)
        // Project galactic centre onto the view plane.
        let rel = gc  // direction on the sky (from anywhere; it's at infinity)
        let x = dot(rel, right0)
        let y = dot(rel, up0)
        if x * x + y * y < 1e-8 { return pose }
        let ang = atan2(y, x)   // current angle of GC in the view (0 = right, π/2 = up)
        let want: Double
        switch milkyWay {
        case .none: return pose
        case .left: want = .pi            // left
        case .lowerLeft: want = -2.4      // a bit below left
        case .lowerRight: want = -0.6
        case .lower: want = -.pi / 2
        }
        let roll = want - ang
        let c = cos(roll), s = sin(roll)
        let up = normalize(up0 * c + right0 * s)
        return CameraPose(position: pose.position, lookAt: pose.lookAt, up: up)
    }

    // MARK: Saturn + moon (opening / launch 2)

    enum MoonStyle { case close, wide }

    static func saturnMoon(_ state: EphemerisState, style: MoonStyle, drift: Double) -> CameraPose {
        let saturn = state[.saturn]
        let moon = state[.mimas]
        let sun = state[.sun]
        let toSat = normalize(saturn - moon)
        // Close: tight behind Mimas so Saturn fills and crops; wide: further back, Sun enters.
        let back0: Double = style == .close ? 2_400 : 9_500
        let back1: Double = style == .close ? 3_800 : 11_000
        let back = back0 + (back1 - back0) * drift
        // Slight side offset so the rings read diagonally and Saturn sits to the right.
        let pole = poleEcliptic(.saturn, state: state)
        var up = pole
        var right = cross(toSat, up)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        up = normalize(cross(right, toSat))
        let side: Double = style == .close ? 400 : 1_200
        let lift: Double = style == .close ? 280 : 900
        var cam = moon - toSat * back + right * side + up * lift
        // Look-at: close looks just past the moon toward Saturn's left-of-centre (Saturn crops on the right).
        // Wide looks more toward a point between Saturn and the Sun so the Sun appears on the left.
        let look: V3
        if style == .close {
            look = moon + toSat * (6_000 + 3_000 * drift) - right * 2_500
        } else {
            let sunDir = normalize(sun - saturn)
            look = saturn * 0.82 + moon * 0.18 + sunDir * 80_000 - right * 8_000
        }
        // Slow orbit: a few degrees around Saturn's pole over the minute.
        if drift > 0 {
            let angle = rad(style == .close ? 7 : 4) * drift
            let k = up
            let r = cam - saturn
            cam = saturn + r * cos(angle) + cross(k, r) * sin(angle) + k * dot(k, r) * (1 - cos(angle))
        }
        return CameraPose(position: cam, lookAt: look, up: up)
    }

    // MARK: Saturn + Sun + belt (launch 1)

    static func saturnSunBand(_ state: EphemerisState, drift: Double) -> CameraPose {
        let saturn = state[.saturn]
        let sun = state[.sun]
        let pole = poleEcliptic(.saturn, state: state)
        let toSun = normalize(sun - saturn)
        // Just above the ring plane, far enough that the rings are a wide ellipse and the Sun sits above.
        let dist = 1.15e6 + 80_000 * drift   // ~8 Saturn-ring-radii; Saturn is medium in frame
        var right = cross(toSun, pole)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        let above = normalize(pole - toSun * dot(pole, toSun))
        // Camera slightly sunward of Saturn's "side", a little above the rings, looking at a point above Saturn
        // so Saturn sits slightly below centre and the Sun + belt sit above it.
        let cam = saturn - toSun * (dist * 0.15) + right * (dist * 0.85) + above * (dist * 0.22)
        let look = saturn + toSun * 220_000 + above * 80_000
        return CameraPose(position: cam, lookAt: look, up: above)
    }

    // MARK: Saturn tilted globe + small moon above (launch 6 / tour b)

    static func saturnTiltedMoon(_ state: EphemerisState, drift: Double) -> CameraPose {
        let saturn = state[.saturn]
        let enc = state[.enceladus]
        let pole = poleEcliptic(.saturn, state: state)
        let r = Catalog.body(.saturn).radiusKm
        let dist = distanceForWidthFill(radiusKm: r, fill: 0.62) * (1 + 0.06 * drift)
        let toMoon = normalize(enc - saturn)
        var right = cross(toMoon, pole)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        // Place the camera so Enceladus projects above the globe; rings sweep diagonally.
        let up = normalize(toMoon - right * 0.15)
        let toSun = normalize(state[.sun] - saturn)
        var face = normalize(-toSun * 0.55 + right * 0.7 + pole * 0.35)
        let cam = saturn + face * dist
        // Look slightly below Saturn so the moon has room above, globe sits centre-left-ish.
        let look = saturn - up * (r * 0.12) + right * (r * 0.08)
        return CameraPose(position: cam, lookAt: look, up: up)
    }

    // MARK: Saturn from slightly below the rings (launch 7 / tour c)

    static func saturnBelowRings(_ state: EphemerisState) -> CameraPose {
        let saturn = state[.saturn]
        let pole = poleEcliptic(.saturn, state: state)
        let toSun = normalize(state[.sun] - saturn)
        let dist = 420_000.0
        var right = cross(toSun, pole)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        // Slightly below the ring plane, a touch toward the night side so the globe is dimmer.
        let face = normalize(-toSun * 0.25 + right * 0.85 - pole * 0.40)
        let cam = saturn + face * dist
        var pose = CameraPose(position: cam, lookAt: saturn, up: pole)
        pose = rolled(pose, milkyWay: .lower)
        return pose
    }

    // MARK: Earth + Mars (launch 5 / tour a)

    static func earthMars(_ state: EphemerisState) -> CameraPose {
        let earth = state[.earth]
        let mars = state[.mars]
        let sun = state[.sun]
        let r = Catalog.body(.earth).radiusKm
        let dist = distanceForWidthFill(radiusKm: r, fill: 0.50)
        var up = mars - earth
        if length(up) < 1e-8 { up = V3(0, 0, 1) }
        up = normalize(up)
        let toSun = normalize(sun - earth)
        var right = cross(up, toSun)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        up = normalize(cross(toSun, right))  // keep Mars roughly "up", then re-ortho
        // Rebuild so Mars is up in the view and the Earth is well lit.
        var forward = normalize(cross(right, up))          // from camera toward... we'll set cam = earth - forward*dist
        if dot(forward, toSun) > 0 { forward = -forward } // see the lit face
        // Recompute right/up so Mars is above: up should be the component of (mars-earth) ⟂ forward
        let (rt, up2) = basis(forward: forward, hintUp: mars - earth)
        _ = rt
        let cam = earth - forward * dist
        var pose = CameraPose(position: cam, lookAt: earth, up: up2)
        pose = rolled(pose, milkyWay: .left)
        // Rolling for the MW may tilt Mars off "above". Re-roll is a compromise; prefer MW-left as the user asked.
        return pose
    }

    // MARK: Sun + comet (launch 9)

    static func sunComet(_ state: EphemerisState) -> CameraPose {
        let sun = state[.sun]
        let comets: [BodyID] = [.encke, .churyumov, .halley, .swiftTuttle, .haleBopp]
        let comet = comets.min(by: { length(state[$0] - sun) < length(state[$1] - sun) }) ?? .encke
        let p = state[comet]
        let dist = 3.2 * Frames.au
        // Look at the Sun; place the comet in the upper-left of the frame.
        var inward = normalize(p - sun)
        if length(inward) < 1e-8 { inward = V3(1, 0, 0) }
        let upHint = V3(0, 0, 1)
        var right = cross(inward, upHint)
        if length(right) < 1e-8 { right = V3(0, 1, 0) }
        right = normalize(right)
        let up = normalize(cross(right, inward))
        // Camera sits off the Sun–comet line so the comet is upper-left (negative right, positive up).
        let cam = sun - inward * (dist * 0.15) + right * (dist * 0.96) + up * (dist * 0.22)
        let look = sun
        // Roll so the belt/ecliptic runs diagonally (lower-left to upper-right-ish) and the comet stays upper-left.
        var pose = CameraPose(position: cam, lookAt: look, up: up)
        pose = rolled(pose, milkyWay: .lowerRight)
        return pose
    }

    // MARK: Sun streak (tour)

    static func sunStreak(_ state: EphemerisState, drift: Double) -> CameraPose {
        let sun = state[.sun]
        let dist = (11.0 + 0.4 * drift) * Frames.au
        // In the ecliptic (z ≈ 0) so the belt is edge-on.
        let az = rad(18 + 6 * drift)
        let cam = sun + V3(cos(az), sin(az), 0.002) * dist
        let forward = normalize(sun - cam)
        // The ecliptic line in the view is ⟂ to forward and to ecliptic north.
        let streak = normalize(cross(forward, V3(0, 0, 1)))
        // We want `streak` to run lower-left → upper-right, i.e. along (right + up).
        // Choose up so streak · up = streak · right (45°).
        var up = V3(0, 0, 1) - forward * dot(V3(0, 0, 1), forward)
        if length(up) < 1e-8 { up = V3(0, 1, 0) }
        up = normalize(up)
        var right = normalize(cross(forward, up))
        // Rotate around forward until the streak is at 45°.
        let ang = atan2(dot(streak, up), dot(streak, right))
        let want = rad(45)
        let roll = want - ang
        let c = cos(roll), s = sin(roll)
        up = normalize(up * c + right * s)
        return CameraPose(position: cam, lookAt: sun, up: up)
    }
}

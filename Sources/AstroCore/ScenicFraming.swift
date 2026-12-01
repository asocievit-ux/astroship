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
    case titan               // 10: Titan centred, Saturn visible behind, reasonably lit
    case greyMoon            // 11: Rhea centred, Saturn visible behind, reasonably lit
    case saturnMoonWide      // tour: pull back — Saturn on the right, moon to its left, Sun behind
    case sunStreak           // tour: Sun as a point, ecliptic/belt edge-on as a thin diagonal streak
}

public enum ScenicFraming {
    /// The 11 compositions used for 2nd-and-later launches.
    public static let launchShots: [ScenicShot] = [
        .saturnSunBand, .saturnMoonClose, .uranus, .jupiter, .earthMars,
        .saturnTiltedMoon, .saturnBelowRings, .pluto, .sunComet, .titan, .greyMoon
    ]

    /// First-launch galactic overview: ~16 AU from the Sun, 16° above the ecliptic,
    /// behind the Sun along its galactic velocity. Unchanged for the launch view;
    /// the tour helix opening uses `helixOpeningPose` (nearly face-on to the motion axis).
    public static let helixOpeningDistanceKm = 2.45e9
    public static let helixOpeningPitch = 16.0 * .pi / 180
    /// A small tip off the motion axis so the coils read as 3-D rather than flat circles.
    public static let helixOpeningAxisOffset = 2.0 * .pi / 180

    public static func helixOpeningAngles() -> (Double, Double) {
        let v = Frames.eclToScene * GalacticMotion.velocityEcliptic
        let yaw = atan2(v.x, v.z) - .pi
        return (yaw, helixOpeningPitch)
    }

    /// Tour helix opening: camera sits nearly on the Sun's galactic-velocity axis,
    /// behind the Sun and looking along the motion so past trails flare outward
    /// from a centred Sun toward the edges (tight coils near the Sun, long
    /// streaks to the frame). The Milky Way band is rolled to a diagonal.
    public static func helixOpeningPose(state: EphemerisState) -> CameraPose {
        let sun = state[.sun]
        let v = GalacticMotion.velocityEcliptic
        let axis = length(v) > 1e-8 ? normalize(v) : V3(0, 1, 0)
        var tip = cross(axis, V3(0, 0, 1))
        if length(tip) < 1e-6 { tip = cross(axis, V3(1, 0, 0)) }
        tip = normalize(tip)
        let face = normalize(axis * cos(helixOpeningAxisOffset) + tip * sin(helixOpeningAxisOffset))
        let pose = CameraPose(
            position: sun - face * helixOpeningDistanceKm,
            lookAt: sun,
            up: V3(0, 0, 1)
        )
        return rolledToGalacticDiagonal(pose)
    }

    /// Roll around the look axis so the galactic plane traces ~40° (rising to
    /// the right) with the galactic centre on the right side of the frame.
    public static func rolledToGalacticDiagonal(_ pose: CameraPose) -> CameraPose {
        let f = pose.forward
        let (right0, up0) = basis(forward: f, hintUp: pose.up)
        let pole = Frames.galToEcl * V3(0, 0, 1)
        let planeAng = atan2(dot(pole, up0), dot(pole, right0)) + .pi / 2
        var want = rad(40)
        var roll = want - planeAng
        let gc = Frames.eqToEcl * Frames.equatorial(raDeg: 266.4051, decDeg: -28.9362)
        func gcXY(_ roll: Double) -> (Double, Double) {
            let c = cos(roll), s = sin(roll)
            let right = right0 * c - up0 * s
            let up = up0 * c + right0 * s
            return (dot(gc, right), dot(gc, up))
        }
        var (gx, gy) = gcXY(roll)
        if gx < 0 {
            roll += .pi
            (gx, gy) = gcXY(roll)
        }
        if gy > 0 {
            // Keep the centre in the lower half; the band then falls to the right.
            want = -rad(40)
            roll = want - planeAng
            (gx, gy) = gcXY(roll)
            if gx < 0 { roll += .pi }
        }
        let c = cos(roll), s = sin(roll)
        let up = normalize(up0 * c + right0 * s)
        return CameraPose(position: pose.position, lookAt: pose.lookAt, up: up)
    }

    /// Cinematic tour shots whose look-at is a planet, moon, or dwarf (never the Sun or empty space).
    /// Body-stop legs still shuffle; the live tour prepends a fixed helix opening of its own.
    public static let tourShots: [ScenicShot] = [
        .saturnSunBand, .saturnMoonClose, .saturnMoonWide,
        .earthMars, .saturnTiltedMoon, .saturnBelowRings,
        .jupiter, .uranus, .pluto, .titan, .greyMoon
    ]

    /// Legacy name used by older call sites; same as `tourShots`.
    public static var tourOpening: [ScenicShot] { tourShots }

    /// Same framing as `pose`, but the look-at is snapped to the focused body so the view centre
    /// is always a planet, moon, or dwarf.
    public static func tourPose(_ shot: ScenicShot, state: EphemerisState, drift: Double = 0) -> CameraPose {
        let p = pose(shot, state: state, drift: drift)
        return CameraPose(position: p.position, lookAt: state[focus(of: shot)], up: p.up)
    }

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
        case .titan:             return moonLaunchPose(state, id: .titan)
        case .greyMoon:          return moonLaunchPose(state, id: .rhea)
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

    /// Picker-arrival framing: the globe fills this fraction of the screen width
    /// (~30%; Saturn's rings then span roughly two-thirds).
    public static let pickerArrivalFill = 0.30

    /// Quarter-phase for a picker arrival on a planet: terminator vertical, lit side on the right.
    public static let pickerPhaseAngle = rad(90)

    public static func distanceForWidthFill(radiusKm: Double, fill: Double, aspect: Double = portraitAspect) -> Double {
        let fovX = 2 * atan(tan(fovY / 2) * max(aspect, 0.05))
        let half = max(fovX * fill / 2, 1e-4)
        return radiusKm / tan(half)
    }

    /// Preferred Sun–body–camera phase for a tour stop (partial terminator, still dayside).
    public static let tourPhaseAngle = rad(30)

    /// Tour-stop camera: dayside, ~30° phase, looking at `id`. For a moon, sit on the far
    /// side so the parent planet stays in the background, leaning toward the sun as far as
    /// that framing allows.
    public static func tourStopPose(id: BodyID, state: EphemerisState, distanceKm: Double) -> CameraPose {
        let body = Catalog.body(id)
        if body.kind == .moon, let parent = body.parent, parent != .sun {
            return moonStopPose(moon: id, parent: parent, state: state, distanceKm: distanceKm)
        }
        return sunlitStopPose(focus: state[id], sun: state[.sun], distanceKm: distanceKm)
    }

    /// Axis of the slow settled orbit: around the Sun–body line for planets/dwarfs (constant
    /// phase, stays on the lit side); around the parent–moon line for moons (parent stays behind).
    public static func tourStopOrbitAxis(id: BodyID, state: EphemerisState) -> V3 {
        let p = state[id]
        let sun = state[.sun]
        let toSun = length(sun - p) > 1 ? normalize(sun - p) : V3(0, 0, 1)
        let body = Catalog.body(id)
        if body.kind == .moon, let parent = body.parent, parent != .sun {
            let far = p - state[parent]
            if length(far) > 1 { return normalize(far) }
        }
        return toSun
    }

    /// Camera roughly between the Sun and the body, offset by `phase` for a crescent terminator.
    public static func sunlitStopPose(focus: V3, sun: V3, distanceKm: Double,
                                     phase: Double = tourPhaseAngle) -> CameraPose {
        let toSun = length(sun - focus) > 1 ? normalize(sun - focus) : V3(1, 0, 0)
        let pole = V3(0, 0, 1)
        var right = cross(toSun, pole)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        let up = normalize(cross(right, toSun))
        let pitch = rad(10)
        let pitched = normalize(toSun * cos(pitch) + up * sin(pitch))
        var face = normalize(pitched * cos(phase) + right * sin(phase))
        // Keep the camera on the dayside even if the numbers drift.
        if dot(face, toSun) < 0 { face = normalize(face - 2 * toSun * dot(face, toSun)) }
        return CameraPose(position: focus + face * distanceKm, lookAt: focus, up: up)
    }

    /// Moon centred in the foreground, parent planet behind it, moon reasonably sunlit.
    static func moonStopPose(moon: BodyID, parent: BodyID, state: EphemerisState, distanceKm: Double) -> CameraPose {
        let m = state[moon]
        let p = state[parent]
        let sun = state[.sun]
        let toSun = length(sun - m) > 1 ? normalize(sun - m) : V3(1, 0, 0)
        var far = m - p
        if length(far) < 1 { far = toSun }
        far = normalize(far)

        let rMoon = Catalog.body(moon).radiusKm
        let pb = Catalog.body(parent)
        let rParent = pb.radiusKm * max(pb.shape.x, pb.shape.y, pb.shape.z, 1)
        let sep = max(length(m - p), 1)
        let moonAng = atan(rMoon / max(distanceKm, 1))
        let parentAng = atan(rParent / max(sep + distanceKm, 1))
        // Offset so the parent peeks out beside the moon, still inside a 50° vertical FOV.
        let maxFromFar = fovY / 2 - rad(4)
        let peek = moonAng + min(parentAng * 0.35, rad(8)) + rad(6)
        let offset = min(max(peek, rad(10)), maxFromFar)

        var upHint = V3(0, 0, 1)
        if abs(dot(upHint, far)) > 0.95 { upHint = V3(1, 0, 0) }
        var right = cross(far, upHint)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        let up = normalize(cross(right, far))

        let litInPlane = toSun - far * dot(toSun, far)
        var u = length(litInPlane) > 1e-6 ? normalize(litInPlane) : up
        u = normalize(u + up * 0.25)
        u = normalize(u - far * dot(u, far))
        if length(u) < 1e-6 { u = up }

        var face = normalize(far * cos(offset) + u * sin(offset))
        // If that azimuth is still poorly lit, lean as far toward the Sun as the parent-in-frame cone allows.
        if dot(face, toSun) < cos(rad(50)), length(litInPlane) > 1e-6 {
            let toward = normalize(litInPlane)
            face = normalize(far * cos(maxFromFar) + toward * sin(maxFromFar))
        }
        var camUp = up
        if abs(dot(camUp, face)) > 0.95 { camUp = right }
        camUp = normalize(camUp - face * dot(camUp, face))
        return CameraPose(position: m + face * distanceKm, lookAt: m, up: camUp)
    }

    /// Picker arrival pose. Planets and dwarfs: half-lit (~90° phase), terminator vertical
    /// through the centre, lit side on the right, globe ~30% of the width. Moons: parent
    /// planet in the background, reasonably lit (same as a tour stop). The flight itself
    /// is a straight line from the current camera to this pose.
    public static func pickerArrivalPose(id: BodyID, state: EphemerisState, distanceKm: Double,
                                        fromCamera: V3, fromUp: V3) -> CameraPose {
        _ = fromCamera; _ = fromUp
        let body = Catalog.body(id)
        if body.kind == .moon, let parent = body.parent, parent != .sun {
            return tourStopPose(id: id, state: state, distanceKm: distanceKm)
        }
        if body.kind == .star {
            return sunlitStopPose(focus: state[id], sun: state[.sun], distanceKm: distanceKm)
        }
        return pickerPlanetPose(focus: state[id], sun: state[.sun], distanceKm: distanceKm)
    }

    /// Half-lit planet: camera 90° from the Sun so the terminator is a vertical midline
    /// and the dayside sits on the right.
    public static func pickerPlanetPose(focus: V3, sun: V3, distanceKm: Double) -> CameraPose {
        let toSun = length(sun - focus) > 1 ? normalize(sun - focus) : V3(1, 0, 0)
        var hint = V3(0, 0, 1)
        if abs(dot(hint, toSun)) > 0.95 { hint = V3(1, 0, 0) }
        var face = cross(toSun, hint)
        if length(face) < 1e-8 { face = V3(1, 0, 0) }
        face = normalize(face)
        // Up is the hint projected perpendicular to the Sun, so the terminator is vertical
        // even when the body sits well off the ecliptic (Haumea, Makemake).
        var camUp = cross(face, toSun)
        if length(camUp) < 1e-8 { camUp = hint }
        camUp = normalize(camUp)
        return CameraPose(position: focus + face * distanceKm, lookAt: focus, up: camUp)
    }

    /// 2nd+ launch composition for a featured moon: globe ~40% of width, parent in the background.
    static func moonLaunchPose(_ state: EphemerisState, id: BodyID) -> CameraPose {
        let r = Catalog.body(id).radiusKm
        let d = distanceForWidthFill(radiusKm: r, fill: 0.40)
        return tourStopPose(id: id, state: state, distanceKm: d)
    }

    /// Sunward three-quarter view used as the destination of a body-picker flight.
    public static func arrivalPose(focus: V3, sun: V3, distanceKm: Double) -> CameraPose {
        let toSun = length(sun - focus) > 1 ? normalize(sun - focus) : V3(1, 0, 0)
        let pole = V3(0, 0, 1)
        var right = cross(toSun, pole)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        let up = normalize(cross(right, toSun))
        // Dayside three-quarter, modestly above the ecliptic so Saturn's rings open
        // as a wide ellipse (not a face-on disc) and the globe is sunlit.
        let face = normalize(toSun * 0.55 + right * 0.72 + up * 0.32)
        return CameraPose(position: focus + face * distanceKm, lookAt: focus, up: up)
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
        // Camera opposite the Sun (or rotated around `up` by `angle`) so we see the lit / half-lit face.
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
            let towardSun = sunDir * 80_000
            let towardMoon = moon * 0.18
            look = saturn * 0.82 + towardMoon + towardSun - right * 8_000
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
        let r = Catalog.body(.saturn).radiusKm
        // Medium globe with a wide ring ellipse, a little sky above. From this close the Sun sits
        // almost on Saturn in the sky; a three-quarter, slightly-above-the-rings view keeps the
        // globe centred in the lower half and the rings reading as an ellipse.
        let dist = distanceForWidthFill(radiusKm: r * 2.25, fill: 0.78) * (1 + 0.05 * drift)
        var right = cross(toSun, pole)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        let above = normalize(pole - toSun * dot(pole, toSun))
        let face = normalize(-toSun * 0.20 + right * 0.90 + above * 0.38)
        let cam = saturn + face * dist
        let look = saturn - above * (r * 0.45)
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
        let face = normalize(-toSun * 0.55 + right * 0.7 + pole * 0.35)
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
        let upAxis = length(mars - earth) > 1e-8 ? normalize(mars - earth) : V3(0, 0, 1)
        let toSun = normalize(sun - earth)
        // Camera stays in the plane through Earth ⟂ Earth–Mars so Mars sits directly above.
        // Among those headings, pick a lit face with the galactic centre on the left.
        var x0 = toSun - upAxis * dot(toSun, upAxis)
        if length(x0) < 1e-8 { x0 = V3(1, 0, 0) - upAxis * upAxis.x }
        if length(x0) < 1e-8 { x0 = V3(0, 1, 0) }
        x0 = normalize(x0)
        let y0 = normalize(cross(upAxis, x0))
        let gc = Frames.eqToEcl * Frames.equatorial(raDeg: 266.4051, decDeg: -28.9362)
        var bestAng = 0.0, bestScore = -1e99
        for i in 0..<36 {
            let ang = Double(i) * (.pi / 36) - .pi / 2
            let dir = x0 * cos(ang) + y0 * sin(ang)   // Earth → camera
            if dot(dir, toSun) > 0.15 { continue }     // night side
            let forward = -dir
            let right = normalize(cross(forward, upAxis))
            let lit = -dot(dir, toSun)
            let left = -dot(gc, right)
            let score = lit * 0.6 + left
            if score > bestScore { bestScore = score; bestAng = ang }
        }
        let dir = x0 * cos(bestAng) + y0 * sin(bestAng)
        let cam = earth + dir * dist
        return CameraPose(position: cam, lookAt: earth, up: upAxis)
    }

    // MARK: Sun + comet (launch 9)

    static func sunComet(_ state: EphemerisState) -> CameraPose {
        let sun = state[.sun]
        let comets: [BodyID] = [.encke, .churyumov, .halley, .swiftTuttle, .haleBopp]
        let comet = comets.min(by: { length(state[$0] - sun) < length(state[$1] - sun) }) ?? .encke
        let p = state[comet]
        var inward = normalize(p - sun)
        if length(inward) < 1e-8 { inward = V3(1, 0, 0) }
        // Close enough that the Sun glow dominates the frame; the nearest comet sits upper-left
        // with its tail pointing away from the Sun, and the ecliptic/belt running diagonally.
        let dist = 0.55 * Frames.au
        var right = cross(inward, V3(0, 0, 1))
        if length(right) < 1e-8 { right = V3(0, 1, 0) }
        right = normalize(right)
        let up = normalize(cross(right, inward))
        let cam = sun - inward * (dist * 0.25) + right * (dist * 0.95) + up * (dist * 0.22)
        let look = sun + inward * (0.08 * Frames.au) - right * (0.05 * Frames.au) + up * (0.04 * Frames.au)
        let rolledUp = normalize(up + right * 0.45)
        return CameraPose(position: cam, lookAt: look, up: rolledUp)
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
        let right = normalize(cross(forward, up))
        // Rotate around forward until the streak is at 45°.
        let ang = atan2(dot(streak, up), dot(streak, right))
        let want = rad(45)
        let roll = want - ang
        let c = cos(roll), s = sin(roll)
        up = normalize(up * c + right * s)
        return CameraPose(position: cam, lookAt: sun, up: up)
    }
}

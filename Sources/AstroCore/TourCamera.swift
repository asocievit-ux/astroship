import Foundation
import simd

/// A tour stop the camera can settle on or fly to. Kept in AstroCore so the
/// body-relative pose can be evaluated (and tested) with the same ephemeris
/// used to place the bodies.
public enum TourStopKind: Equatable, Sendable {
    case body(BodyID, distanceKm: Double)
    case belt(distanceKm: Double)
    case scenic(ScenicShot)

    public var focus: BodyID {
        switch self {
        case .body(let id, _): return id
        case .belt: return .sun
        case .scenic(let shot): return ScenicFraming.focus(of: shot)
        }
    }
}

/// Tour-stop and tour-flight poses, always computed in Double kilometres relative
/// to the focused body in the *same* `EphemerisState` the renderer uses that frame.
public enum TourCamera {
    /// About 2° per second (~44° over a 22-second stop), one direction only.
    public static let settledOrbitRate = 2.0 * .pi / 180

    /// Monotonic inward ease (12% closer over a long stop). No oscillation.
    public static func settledDolly(elapsed t: Double) -> Double {
        1 - 0.12 * (1 - exp(-max(t, 0) / 28))
    }

    public static func arrivalPose(_ kind: TourStopKind, state: EphemerisState) -> CameraPose {
        switch kind {
        case .body(let id, let d):
            return ScenicFraming.tourStopPose(id: id, state: state, distanceKm: d)
        case .belt(let d):
            return beltArrivalPose(state: state, distanceKm: d)
        case .scenic(let shot):
            return ScenicFraming.tourPose(shot, state: state, drift: 0)
        }
    }

    /// Settled view of a stop at `elapsed` seconds after arrival. The slow orbit
    /// and dolly are monotonic (constant-rate orbit, inward-only dolly) so the
    /// camera never ping-pongs left/right. Moons orbit around the parent–moon
    /// line so the parent stays behind; planets orbit the Sun–body line so the
    /// phase stays ~30°.
    public static func settledPose(_ kind: TourStopKind, state: EphemerisState, elapsed t: Double) -> CameraPose {
        let base = arrivalPose(kind, state: state)
        let focus = state[kind.focus]
        let axis: V3
        switch kind {
        case .body(let id, _):
            axis = ScenicFraming.tourStopOrbitAxis(id: id, state: state)
        case .belt, .scenic:
            axis = length(base.up) > 1e-8 ? base.up : V3(0, 0, 1)
        }
        return orbit(base, around: focus, angle: t * settledOrbitRate,
                     dolly: settledDolly(elapsed: t), axis: axis)
    }

    /// Flight from an exact start pose to the *live* arrival (settled at t = 0) of
    /// `to`. `t = 0` is identically `from`; `t = 1` is identically the live
    /// destination, so there is no jump at either end when the destination is
    /// re-anchored to the moving body each frame.
    public static func flyPose(from: CameraPose, to: TourStopKind, state: EphemerisState, t: Double,
                               duration: Double? = nil) -> CameraPose {
        let dest = settledPose(to, state: state, elapsed: 0)
        let T = duration ?? TourFlight.duration(from: from, to: dest)
        return TourFlight.interpolate(from: from, to: dest, t: t, duration: T)
    }

    public static func orbit(_ pose: CameraPose, around focus: V3, angle: Double, dolly: Double, axis: V3) -> CameraPose {
        var r = pose.position - focus
        var ax = length(axis) > 1e-8 ? normalize(axis) : V3(0, 0, 1)
        if length(r) < 1e-6 {
            return CameraPose(position: pose.position, lookAt: focus, up: pose.up)
        }
        if abs(dot(normalize(r), ax)) > 0.98 {
            let hint = abs(ax.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)
            ax = normalize(cross(ax, hint))
        }
        let c = cos(angle), s = sin(angle)
        func rot(_ v: V3) -> V3 { v * c + cross(ax, v) * s + ax * dot(ax, v) * (1 - c) }
        r = rot(r) * dolly
        var up = rot(pose.up)
        if length(up) < 1e-8 { up = ax }
        return CameraPose(position: focus + r, lookAt: focus, up: normalize(up))
    }

    public static func beltArrivalPose(state: EphemerisState, distanceKm: Double) -> CameraPose {
        let p = state[.sun]
        let face = normalize(V3(1, 0.2, 0.4))
        let right = normalize(cross(face, V3(0, 0, 1)))
        let up = normalize(cross(right, face))
        return CameraPose(position: p + face * distanceKm, lookAt: p, up: up)
    }
}

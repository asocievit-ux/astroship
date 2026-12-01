import Foundation
import simd
import AstroCore

/// Anything the user can fly to, follow, or (when it moves) ride in UFO view.
enum UFOEntity: Hashable, Identifiable {
    case spot(UFOSpot)
    case saucer(Int)
    case orbs

    var id: String {
        switch self {
        case .spot(let s): return s.rawValue
        case .saucer(let i): return "saucer-\(i)"
        case .orbs: return "orbs"
        }
    }

    var localizedName: String {
        switch self {
        case .spot(let s): return s.localizedName
        case .saucer, .orbs: return L("ufo.spot.saucer")
        }
    }

    /// Localization key under `ufo.info.<key>.{what,reported,official}`.
    var infoKey: String {
        switch self {
        case .spot(let s): return s.rawValue
        case .saucer, .orbs: return "saucer"
        }
    }

    var focus: BodyID {
        switch self {
        case .spot(let s): return s.focus
        case .saucer, .orbs: return .sun
        }
    }

    var spot: UFOSpot? {
        if case .spot(let s) = self { return s }
        return nil
    }

    /// First-person rider camera only makes sense for moving craft, not landforms or sky pulses.
    var canRide: Bool {
        switch self {
        case .saucer, .orbs: return true
        case .spot(let s):
            switch s {
            case .cydonia, .moonBase, .phobosMonolith, .sunAnomalies, .wow, .tabby:
                return false
            default:
                return true
            }
        }
    }
}

/// Live ecliptic position of a UFO-mode object, published each frame for the camera and hit testing.
struct UFOTrack: Equatable {
    var entity: UFOEntity
    var position: V3
    var velocity: V3
    var radiusKm: Double
    var forward: V3
}

/// Invisible tap target (no on-screen marker). Generous so small/fast craft can be picked.
struct UFOMarker {
    var entity: UFOEntity
    var point: CGPoint
    var radius: CGFloat
}

extension UFOSpots {

    /// Characteristic physical sizes (km). Used for mesh scale and camera distance — never
    /// enlarged with viewing distance, never given a minimum pixel size.
    static func trueRadiusKm(_ entity: UFOEntity) -> Double {
        switch entity {
        case .saucer: return 0.015
        case .orbs: return 0.012
        case .spot(let s):
            switch s {
            case .ticTac: return 0.006
            case .blackKnight: return 0.016
            case .oumuamua: return 0.20
            case .saturnObject: return 4.0
            case .apollo: return 0.04
            case .sts75: return 0.08
            case .issLights: return 0.05
            case .phoenix: return 0.06
            case .sunAnomalies: return Catalog.body(.sun).radiusKm * 0.26
            case .cydonia: return 12
            case .moonBase: return 0.4
            case .phobosMonolith: return 0.05
            case .wow, .tabby: return 1
            }
        }
    }

    /// Camera distance that lets a true-size object read clearly, without scaling the mesh.
    static func observeDistanceKm(_ entity: UFOEntity) -> Double {
        switch entity {
        case .saucer: return 0.12
        case .orbs: return 0.18
        case .spot(let s):
            switch s {
            case .ticTac: return 0.08
            case .blackKnight: return 0.16
            case .oumuamua: return 2.4
            case .saturnObject: return 80
            case .apollo: return 0.8
            case .sts75: return 18
            case .issLights: return 12
            case .phoenix: return 4
            case .cydonia, .moonBase, .phobosMonolith, .sunAnomalies, .wow, .tabby:
                return 0
            }
        }
    }

    struct SiphonLayout: Equatable {
        var sphere: V3
        var attach: V3
        var camera: V3
        var up: V3
        var lookAt: V3
        var sphereRadiusKm: Double
        var tubeFrom: V3
    }

    /// Cinematic SDO-limb composition: huge dark sphere overlapping the solar limb, thin
    /// dark tube reaching into the granulated surface. Independent of the live camera so
    /// the nodes, the UFO Spot pose and screenshots agree.
    static func siphonLayout(st: EphemerisState, index: Int = 0) -> SiphonLayout {
        let sun = st[.sun]
        let sunR = Catalog.body(.sun).radiusKm
        let yaw = index == 0 ? 0.16 : -0.40
        let pitch = index == 0 ? 0.42 : 0.28
        let camDir = normalize(V3(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch)))
        // Close enough that the sphere fills the lower-left like the SDO crop, but far
        // enough that the limb, the tube and the granulated surface stay in frame.
        let cam = sun + camDir * (sunR * (index == 0 ? 1.95 : 2.20))
        let toCam = normalize(cam - sun)
        var right = cross(toCam, V3(0, 0, 1))
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        let camUp = normalize(cross(right, toCam))
        // Bright rim runs diagonally; contact sits upper-right of the dark sphere.
        let az = index == 0 ? 0.20 : -0.22
        let limbDir = normalize(toCam * 0.80 + right * az + camUp * 0.16)
        let attach = sun + limbDir * sunR
        let sphereR = sunR * (index == 0 ? 0.26 : 0.18)
        // Sphere lower-left, overlapping the limb, barely in front — not covering the tube.
        let sphere = attach - right * (sphereR * 1.08) - camUp * (sphereR * 0.98) + toCam * (sphereR * 0.10)
        let toAttach = attach - sphere
        // Start the tube on the outward rim so it is a clear run onto the photosphere.
        let tubeFrom = sphere + normalize(toAttach) * (sphereR * 1.02)
        let look = tubeFrom * 0.40 + attach * 0.60
        return SiphonLayout(sphere: sphere, attach: attach, camera: cam, up: camUp,
                            lookAt: look, sphereRadiusKm: sphereR, tubeFrom: tubeFrom)
    }

    /// Side-on observe pose around a live track, parent body kept in the background when possible.
    static func observePose(entity: UFOEntity, track: UFOTrack?, now: CFTimeInterval,
                            state st: EphemerisState) -> CameraPose {
        if let spot = entity.spot {
            return pose(spot, now: now, state: st, pinned: true)
        }
        let p = track?.position ?? st[entity.focus]
        let r = track?.radiusKm ?? trueRadiusKm(entity)
        let d = max(observeDistanceKm(entity), r * 8, 0.08)
        var back = track.map { length($0.forward) > 1e-8 ? $0.forward : V3(1, 0, 0) } ?? V3(1, 0, 0)
        if length(back) < 1e-8 { back = V3(1, 0, 0) }
        back = normalize(back)
        var side = cross(back, V3(0, 0, 1))
        if length(side) < 1e-8 { side = V3(1, 0, 0) }
        side = normalize(side)
        let cam = p - back * (d * 0.35) + side * (d * 0.75) + V3(0, 0, 1) * (d * 0.2)
        return CameraPose(position: p + normalize(cam - p) * d, lookAt: p, up: V3(0, 0, 1))
    }

    /// First-person ride: slightly behind the craft, looking along a *smoothed* forward so
    /// right-angle dashes do not jerk the camera.
    static func riderPose(position: V3, forward: V3, up: V3, radiusKm: Double) -> CameraPose {
        var fwd = forward
        if length(fwd) < 1e-8 { fwd = V3(1, 0, 0) }
        fwd = normalize(fwd)
        var u = up
        if length(u) < 1e-8 { u = V3(0, 0, 1) }
        u = u - fwd * dot(u, fwd)
        if length(u) < 1e-8 { u = V3(0, 0, 1) } else { u = normalize(u) }
        let back = max(radiusKm * 14, 0.06)
        let cam = position - fwd * back + u * (back * 0.18)
        return CameraPose(position: cam, lookAt: cam + fwd * (back * 8), up: u)
    }
}

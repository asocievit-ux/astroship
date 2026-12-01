import Foundation
import QuartzCore
import simd
import AstroCore

/// Tour mode: a calm, automatic camera journey. It opens with a handful of cinematic framings
/// (Saturn and a moon, then the user's reference compositions), then visits the Sun, each planet,
/// each major moon, the asteroid belt, dwarf planets and comets — about one minute at every stop,
/// ~50 minutes in all. UI bars stay hidden; a tap ends it. Simulation time runs at 1× (LIVE).
///
/// Between stops the camera flies quickly through space (ease-in, fast middle, then a long ease-out
/// so the next body is visible from far away and grows gradually). During a stop the camera drifts
/// slowly.
enum TourStop: Equatable {
    case body(BodyID)
    case belt

    static let all: [TourStop] = {
        let b: [BodyID] = [.sun, .mercury, .venus, .earth, .moon, .mars, .phobos, .deimos]
        let after: [BodyID] = [.ceres, .vesta,
                               .jupiter, .io, .europa, .ganymede, .callisto,
                               .saturn, .mimas, .enceladus, .tethys, .dione, .rhea, .titan, .iapetus,
                               .uranus, .miranda, .ariel, .umbriel, .titania, .oberon,
                               .neptune, .triton,
                               .pluto, .charon, .eris, .haumea, .makemake,
                               .halley, .encke, .churyumov, .swiftTuttle, .haleBopp]
        return b.map { .body($0) } + [.belt] + after.map { .body($0) }
    }()

    var focus: BodyID { if case .body(let id) = self { return id }; return .sun }

    /// Camera distance at arrival; the camera then eases in to `closeFactor` of it.
    var distanceKm: Double {
        switch self {
        case .belt: return 1.9e9
        case .body(let id): return ViewerState.defaultDistance(id) * 1.7
        }
    }
    var closeFactor: Double { self == .belt ? 0.8 : 0.62 }
}

/// One leg of the tour: a cinematic framing, or one of the classic body/belt stops.
enum TourLeg: Equatable {
    case scenic(ScenicShot)
    case stop(TourStop)

    static let all: [TourLeg] = ScenicFraming.tourOpening.map { .scenic($0) } + TourStop.all.map { .stop($0) }

    var focus: BodyID {
        switch self {
        case .scenic(let s): return ScenicFraming.focus(of: s)
        case .stop(let s): return s.focus
        }
    }
}

@MainActor
final class TourDirector {
    static let stopSeconds = 60.0
    private weak var model: AppModel?
    private var timer: Timer?
    private var index = 0
    private var stopStart: CFTimeInterval = 0
    private var yaw0 = 0.0
    private var flyFrom: CameraPose?
    private var flyTo: CameraPose?
    private var flyStart: CFTimeInterval = 0
    private var flyDuration: CFTimeInterval = 0

    init(model: AppModel) { self.model = model }

    var running: Bool { timer != nil }
    var currentIndex: Int { index }

    /// When true, the current fly is held at `debugFlyHold` (for mid-flight screenshots).
    var debugFlyHold: Double?

    func start(at first: Int = 0) {
        guard let model else { return }
        stop()
        model.mode = .heliocentric
        model.goLive()
        model.setRate(1)                     // orbital time: real time, current date
        model.showInfo = false
        index = max(0, min(first, TourLeg.all.count - 1))
        begin(TourLeg.all[index], flying: index > 0)
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        flyFrom = nil
        flyTo = nil
        debugFlyHold = nil
        model?.viewer.customPose = nil
        model?.viewer.scenicShot = nil
        model?.viewer.scenicDrift = 0
    }

    /// For screenshots: start a fly between two legs and hold it at `progress` (0...1).
    func startHeldFly(from: Int, to: Int, progress: Double) {
        guard let model else { return }
        stop()
        model.mode = .heliocentric
        model.goLive()
        model.setRate(1)
        model.showInfo = false
        let a = max(0, min(from, TourLeg.all.count - 1))
        let b = max(0, min(to, TourLeg.all.count - 1))
        index = b
        stopStart = CACurrentMediaTime()
        let st = Ephemeris.state(jd: model.viewer.clock.jd)
        flyFrom = pose(TourLeg.all[a], state: st, drift: 0)
        flyTo = pose(TourLeg.all[b], state: st, drift: 0)
        flyStart = CACurrentMediaTime()
        flyDuration = TourFlight.duration(from: flyFrom!, to: flyTo!)
        debugFlyHold = min(max(progress, 0), 0.99)
        apply(TourFlight.interpolate(from: flyFrom!, to: flyTo!, t: debugFlyHold!), focus: TourLeg.all[b].focus)
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func begin(_ leg: TourLeg, flying: Bool) {
        guard let model else { return }
        stopStart = CACurrentMediaTime()
        let st = Ephemeris.state(jd: model.viewer.clock.jd)
        let dest = pose(leg, state: st, drift: 0)
        if flying, let current = currentPose(state: st) {
            flyFrom = current
            flyTo = dest
            flyStart = CACurrentMediaTime()
            flyDuration = TourFlight.duration(from: current, to: dest)
        } else {
            flyFrom = nil
            flyTo = nil
            if case .scenic(let shot) = leg {
                applyScenic(shot, drift: 0)
            } else {
                apply(dest, focus: leg.focus)
                if case .stop = leg { seedOrbit(dest, focus: leg.focus) }
            }
        }
        yaw0 = model.viewer.yaw
    }

    private func tick() {
        guard let model else { return }
        let now = CACurrentMediaTime()
        let st = Ephemeris.state(jd: model.viewer.clock.jd)
        let leg = TourLeg.all[index]

        if let hold = debugFlyHold, let a = flyFrom, let b = flyTo {
            apply(TourFlight.interpolate(from: a, to: b, t: hold), focus: leg.focus)
            return
        }

        if let a = flyFrom, let b = flyTo {
            var u = (now - flyStart) / max(flyDuration, 0.1)
            if u >= 1 {
                flyFrom = nil
                flyTo = nil
                if case .scenic(let shot) = leg {
                    applyScenic(shot, drift: 0)
                } else {
                    apply(b, focus: leg.focus)
                    if case .stop = leg { seedOrbit(b, focus: leg.focus) }
                }
                yaw0 = model.viewer.yaw
            } else {
                apply(TourFlight.interpolate(from: a, to: b, t: u), focus: leg.focus)
            }
        } else {
            // Settled: slow drift for cinematic shots; gentle orbit for body stops.
            let t = now - stopStart
            switch leg {
            case .scenic(let shot):
                let drift = min(1, t / Self.stopSeconds)
                applyScenic(shot, drift: drift)
            case .stop(let s):
                let ease = TourFlight.smooth(min(1, t / Self.stopSeconds))
                model.viewer.yaw = yaw0 + 2 * .pi / 3 * ease
                let basePitch = s == .belt ? 0.42 : 0.22
                model.viewer.pitch = basePitch + 0.12 * sin(t / Self.stopSeconds * 2 * .pi)
                let k = TourFlight.smooth(min(1, t / Self.stopSeconds))
                let d = s.distanceKm * (1 - (1 - s.closeFactor) * k)
                model.viewer.distanceKm = max(d, ViewerState.minDistance(s.focus) * 1.2)
                model.viewer.customPose = nil
                model.viewer.scenicShot = nil
                model.viewer.scenicDrift = 0
            }
        }

        if debugFlyHold == nil, stopStart > 0, now - stopStart >= Self.stopSeconds {
            index += 1
            if index >= TourLeg.all.count {
                stop()
                model.endTour(finished: true)
                return
            }
            begin(TourLeg.all[index], flying: true)
        }
    }

    private func pose(_ leg: TourLeg, state: EphemerisState, drift: Double) -> CameraPose {
        switch leg {
        case .scenic(let s):
            return ScenicFraming.pose(s, state: state, drift: drift)
        case .stop(let s):
            return bodyArrivalPose(s, state: state)
        }
    }

    /// A well-lit arrival view of a body (or the belt), used as the fly destination.
    private func bodyArrivalPose(_ s: TourStop, state: EphemerisState) -> CameraPose {
        let focus = s.focus
        let p = state[focus]
        let sun = state[.sun]
        let dist = s.distanceKm
        let toSun = length(sun - p) > 1 ? normalize(sun - p) : V3(1, 0, 0)
        let pole = V3(0, 0, 1)
        var right = cross(toSun, pole)
        if length(right) < 1e-8 { right = V3(1, 0, 0) }
        right = normalize(right)
        let up = normalize(cross(right, toSun))
        let pitch = s == .belt ? 0.42 : 0.22
        // Sit slightly above the ecliptic, sunward-side three-quarter view.
        let face = normalize(-toSun * cos(pitch) * 0.6 + right * 0.75 + up * sin(pitch))
        return CameraPose(position: p + face * dist, lookAt: p, up: up)
    }

    private func currentPose(state: EphemerisState) -> CameraPose? {
        guard let model else { return nil }
        if let p = model.viewer.customPose { return p }
        if let shot = model.viewer.scenicShot {
            return ScenicFraming.pose(shot, state: state, drift: model.viewer.scenicDrift)
        }
        // Reconstruct from the orbit camera.
        let focus = state[model.viewer.focus]
        let yaw = model.viewer.yaw, pitch = model.viewer.pitch, d = model.viewer.distanceKm
        let dirScene = V3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
        let dirEcl = V3(dirScene.x, -dirScene.z, dirScene.y)  // inverse of eclToScene
        return CameraPose(position: focus + dirEcl * d, lookAt: focus, up: V3(0, 0, 1))
    }

    private func apply(_ pose: CameraPose, focus: BodyID) {
        guard let model else { return }
        model.viewer.focus = focus
        model.focus = focus
        model.viewer.fly = nil
        model.viewer.scenicShot = nil
        model.viewer.scenicDrift = 0
        model.viewer.customPose = pose
    }

    /// Settled cinematic shot: let the renderer recompute the pose from the ephemeris each
    /// frame (same path as launch compositions), with a slow drift over the minute.
    private func applyScenic(_ shot: ScenicShot, drift: Double) {
        guard let model else { return }
        model.viewer.focus = ScenicFraming.focus(of: shot)
        model.focus = model.viewer.focus
        model.viewer.fly = nil
        model.viewer.customPose = nil
        model.viewer.scenicShot = shot
        model.viewer.scenicDrift = drift
    }

    private func seedOrbit(_ pose: CameraPose, focus: BodyID) {
        guard let model else { return }
        let st = Ephemeris.state(jd: model.viewer.clock.jd)
        let rel = pose.position - st[focus]
        let scene = Frames.eclToScene * rel
        let d = length(rel)
        model.viewer.focus = focus
        model.focus = focus
        model.viewer.distanceKm = max(d, ViewerState.minDistance(focus))
        if d > 1e-6 {
            model.viewer.pitch = asin(max(-1, min(1, scene.y / d)))
            model.viewer.yaw = atan2(scene.x, scene.z)
        }
        model.viewer.fly = nil
        model.viewer.customPose = nil
    }
}

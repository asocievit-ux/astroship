import Foundation
import QuartzCore
import simd
import AstroCore

/// Tour mode: a calm, automatic camera journey around every planet, moon and dwarf planet
/// in the catalog (35 stops with the current catalog). Each cycle visits every one of those
/// bodies once, in a fresh random order; when the cycle ends the tour shuffles again and
/// continues. UI bars stay hidden; a tap ends it. Simulation time runs at 1× (LIVE). Settled
/// views always look at a planet, moon or dwarf — never the Sun alone, the belt, or empty space.
/// Stops start on the sunlit side (~30° phase). A moon is framed with its parent planet visible
/// behind it, leaning toward the Sun as far as that composition allows.
///
/// Between stops the camera flies quickly through space (ease-in, fast middle, then a long ease-out
/// so the next body is visible from far away and grows gradually). At every stop the camera keeps
/// moving — a slow orbit and slight dolly around the centred body — so the view is never frozen.
enum TourStop: Equatable {
    case body(BodyID)
    case belt

    /// Historic full list (kept for older screenshot names). The live tour uses `tourBodies`.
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

    /// Planets, moons and dwarf planets only (no Sun, belt or comets), taken from the catalog
    /// so a newly added body is included automatically. Currently 35 stops.
    static var tourBodies: [TourStop] { Catalog.tourBodyIDs.map { .body($0) } }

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

/// One leg of the tour: the fixed helix opening, a cinematic framing, or a planet/moon/dwarf stop.
enum TourLeg: Equatable {
    /// Fixed first (and loop) stop: galactic helix, 1 month/s, Sun-centred, UI hidden.
    case helixOpening
    case scenic(ScenicShot)
    case stop(TourStop)

    /// Body-only shuffle (no opening). Used after the helix opening is prepended.
    static func shuffledCourse() -> [TourLeg] {
        TourStop.tourBodies.map { TourLeg.stop($0) }.shuffled()
    }

    /// Live tour: helix opening first, then every catalog planet, moon and dwarf once, shuffled.
    static func liveCourse() -> [TourLeg] {
        [.helixOpening] + shuffledCourse()
    }

    var focus: BodyID {
        switch self {
        case .helixOpening: return .sun
        case .scenic(let s): return ScenicFraming.focus(of: s)
        case .stop(let s): return s.focus
        }
    }

    var isHelixOpening: Bool {
        if case .helixOpening = self { return true }
        return false
    }
}

@MainActor
final class TourDirector {
    static let stopSeconds = 22.0
    private weak var model: AppModel?
    private var timer: Timer?
    private var index = 0
    private(set) var course: [TourLeg] = []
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

    func start(course provided: [TourLeg]? = nil, flyToFirst: Bool = true) {
        guard let model else { return }
        let st0 = Ephemeris.state(jd: model.viewer.clock.jd)
        let from0 = currentPose(state: st0)
        stop()
        model.showInfo = false
        course = provided ?? TourLeg.liveCourse()
        guard !course.isEmpty else { return }
        index = 0
        // Fly from the live camera into the first stop — never teleport there.
        begin(course[0], flying: flyToFirst && from0 != nil, from: from0)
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
        model?.viewer.scenicCenterOnBody = false
    }

    /// For screenshots: start a fly between two legs and hold it at `progress` (0...1).
    func startHeldFly(from: TourLeg, to: TourLeg, progress: Double) {
        guard let model else { return }
        stop()
        model.viewer.mode = .heliocentric
        model.goLive()
        model.setRate(1)
        model.showInfo = false
        course = [from, to]
        index = 1
        stopStart = CACurrentMediaTime()
        let st = Ephemeris.state(jd: model.viewer.clock.jd)
        flyFrom = pose(from, state: st, drift: 0)
        flyTo = pose(to, state: st, drift: 0)
        flyStart = CACurrentMediaTime()
        flyDuration = TourFlight.duration(from: flyFrom!, to: flyTo!)
        debugFlyHold = min(max(progress, 0), 0.99)
        apply(TourFlight.interpolate(from: flyFrom!, to: flyTo!, t: debugFlyHold!, duration: flyDuration), focus: to.focus)
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func begin(_ leg: TourLeg, flying: Bool, from: CameraPose? = nil) {
        guard let model else { return }
        stopStart = CACurrentMediaTime()
        // Apply this leg's rate / orbit mode at the start of the transition so the
        // flight itself already shows the destination world (no snap mid-flight).
        applyAtmosphere(for: leg)
        let st = Ephemeris.state(jd: model.viewer.clock.jd)
        let dest = pose(leg, state: st, drift: 0)
        if flying, let current = from ?? currentPose(state: st) {
            model.hideArrivalName()
            flyFrom = current
            flyTo = dest
            flyStart = CACurrentMediaTime()
            flyDuration = TourFlight.duration(from: current, to: dest)
            // First frame is the current pose (u = 0); never jump to the destination.
            apply(TourFlight.interpolate(from: current, to: dest, t: 0, duration: flyDuration),
                  focus: model.viewer.focus)
        } else {
            flyFrom = nil
            flyTo = nil
            if case .scenic(let shot) = leg {
                applyScenic(shot, drift: 0)
            } else {
                apply(dest, focus: leg.focus)
                if case .stop = leg { seedOrbit(dest, focus: leg.focus) }
            }
            if !leg.isHelixOpening {
                model.showArrivalName(for: leg.focus)
            }
        }
        yaw0 = model.viewer.yaw
    }

    /// Opening stop: galactic helix, 1 month/s, labels off, chrome already hidden.
    /// Body / scenic stops: 1× LIVE, heliocentric, no trails (the usual tour look).
    private func applyAtmosphere(for leg: TourLeg) {
        guard let model else { return }
        model.viewing = true
        model.showInfo = false
        if leg.isHelixOpening {
            model.mode = .galactic
            model.viewer.mode = .galactic
            model.options.trails = true
            model.options.orbits = false
            model.options.belt = true
            model.options.comets = true
            model.options.labels = false
            model.setRate(AppModel.openingRate)
            model.hideArrivalName()
        } else {
            model.mode = .heliocentric
            model.viewer.mode = .heliocentric
            model.options.trails = false
            model.options.orbits = false
            model.options.belt = true
            model.options.comets = true
            model.options.labels = true
            model.goLive()
            model.setRate(1)
        }
    }

    private func tick() {
        guard let model else { return }
        let now = CACurrentMediaTime()
        let st = Ephemeris.state(jd: model.viewer.clock.jd)
        let leg = course[index]

        if let hold = debugFlyHold, let a = flyFrom, let b = flyTo {
            apply(TourFlight.interpolate(from: a, to: b, t: hold, duration: flyDuration), focus: leg.focus)
            return
        }

        if let a = flyFrom {
            // Re-anchor the destination to the live ephemeris every tick so a moving body
            // cannot leave a stale end pose that would jump at arrival.
            let b = pose(leg, state: st, drift: 0)
            flyTo = b
            var u = (now - flyStart) / max(flyDuration, 0.1)
            if u >= 1 {
                flyFrom = nil
                flyTo = nil
                // Arriving pose is settled(t: 0) == live dest; seed yaw/pitch without dropping
                // the locked pose, so the next frame cannot snap onto the orbit camera.
                apply(settledPose(leg, state: st, t: 0), focus: leg.focus)
                if case .stop = leg { seedOrbit(b, focus: leg.focus, keepLockedPose: true) }
                if case .scenic(let shot) = leg { applyScenic(shot, drift: 0) }
                yaw0 = model.viewer.yaw
                stopStart = now   // hold starts on arrival, not when the fly began
                if !leg.isHelixOpening {
                    model.showArrivalName(for: leg.focus)
                }
            } else {
                apply(TourFlight.interpolate(from: a, to: b, t: u, duration: flyDuration), focus: leg.focus)
            }
        } else {
            // Settled: keep moving for the whole stop (constant-rate orbit + slight dolly),
            // always looking at the centred planet, moon or dwarf.
            let t = now - stopStart
            apply(settledPose(leg, state: st, t: t), focus: leg.focus)
        }

        if debugFlyHold == nil, stopStart > 0, now - stopStart >= Self.holdSeconds(for: leg) {
            index += 1
            if index >= course.count {
                // Loop: helix opening first again, then a fresh body shuffle.
                // The opening separates the last body from the next cycle, so no
                // immediate-repeat rotation is needed.
                course = TourLeg.liveCourse()
                index = 0
            }
            begin(course[index], flying: true)
        }
    }

    /// Helix opening is a shorter, locked look at the galactic trails.
    static let helixOpeningSeconds = 10.0

    static func holdSeconds(for leg: TourLeg) -> Double {
        leg.isHelixOpening ? helixOpeningSeconds : stopSeconds
    }

    /// About 2° per second (~44° over a 22-second stop), never easing to a halt.
    private static let settledOrbitRate = 2.0 * .pi / 180

    private func settledPose(_ leg: TourLeg, state: EphemerisState, t: Double) -> CameraPose {
        let base: CameraPose
        let focusP: V3
        switch leg {
        case .helixOpening:
            // Locked Sun-centred helix framing; time at 1 month/s does the motion.
            return ScenicFraming.helixOpeningPose(state: state)
        case .scenic(let shot):
            base = ScenicFraming.tourPose(shot, state: state, drift: 0)
            focusP = state[ScenicFraming.focus(of: shot)]
        case .stop(let s):
            base = bodyArrivalPose(s, state: state)
            focusP = state[s.focus]
        }
        // Monotonic inward dolly (no breathing). One consistent orbit direction — never
        // a left-right sine sway. Moons orbit around the parent–moon line so the parent
        // stays in the background.
        let dolly = 1 - 0.12 * (1 - exp(-t / 28))
        let axis: V3
        if case .stop(let s) = leg, s != .belt {
            axis = ScenicFraming.tourStopOrbitAxis(id: s.focus, state: state)
        } else {
            axis = length(base.up) > 1e-8 ? base.up : V3(0, 0, 1)
        }
        let angle = t * Self.settledOrbitRate
        return Self.orbit(base, around: focusP, angle: angle, dolly: dolly, axis: axis)
    }

    private static func orbit(_ pose: CameraPose, around focus: V3, angle: Double, dolly: Double, axis: V3) -> CameraPose {
        var r = pose.position - focus
        var ax = length(axis) > 1e-8 ? normalize(axis) : V3(0, 0, 1)
        if length(r) < 1e-6 { return CameraPose(position: pose.position, lookAt: focus, up: pose.up) }
        if abs(dot(normalize(r), ax)) > 0.98 {
            ax = normalize(cross(ax, abs(ax.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)))
        }
        let c = cos(angle), s = sin(angle)
        func rot(_ v: V3) -> V3 { v * c + cross(ax, v) * s + ax * dot(ax, v) * (1 - c) }
        r = rot(r) * dolly
        var up = rot(pose.up)
        if length(up) < 1e-8 { up = ax }
        return CameraPose(position: focus + r, lookAt: focus, up: normalize(up))
    }

    private func pose(_ leg: TourLeg, state: EphemerisState, drift: Double) -> CameraPose {
        switch leg {
        case .helixOpening:
            return ScenicFraming.helixOpeningPose(state: state)
        case .scenic(let s):
            return ScenicFraming.tourPose(s, state: state, drift: drift)
        case .stop(let s):
            return bodyArrivalPose(s, state: state)
        }
    }

    /// Arrival view of a body (or the belt), used as the fly destination.
    /// Planets and dwarfs are framed from the sunlit side; moons keep their parent in the background.
    private func bodyArrivalPose(_ s: TourStop, state: EphemerisState) -> CameraPose {
        if s == .belt {
            let p = state[.sun]
            let dist = s.distanceKm
            let pole = V3(0, 0, 1)
            let face = normalize(V3(1, 0.2, 0.4))
            let right = normalize(cross(face, pole))
            let up = normalize(cross(right, face))
            return CameraPose(position: p + face * dist, lookAt: p, up: up)
        }
        return ScenicFraming.tourStopPose(id: s.focus, state: state, distanceKm: s.distanceKm)
    }

    private func currentPose(state: EphemerisState) -> CameraPose? {
        guard let model else { return nil }
        // Same sources as the renderer, so a tour/picker handoff never starts from a
        // reconstructed orbit camera that disagrees with the on-screen pose.
        if let p = model.viewer.approachPose(now: CACurrentMediaTime()) { return p }
        if let p = model.viewer.followPose() { return p }
        if let p = model.viewer.customPose { return p }
        if model.viewer.sleepFraming {
            let p = SleepFraming.pose(sun: state[.sun], saturn: state[.saturn])
            return CameraPose(position: p.position, lookAt: p.lookAt, up: V3(0, 0, 1))
        }
        if let shot = model.viewer.scenicShot {
            return ScenicFraming.tourPose(shot, state: state, drift: model.viewer.scenicDrift)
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
        model.viewer.approachFly = nil
        model.viewer.scenicShot = nil
        model.viewer.scenicDrift = 0
        model.viewer.scenicCenterOnBody = false
        model.viewer.sleepFraming = false
        model.viewer.customPose = pose
    }

    /// Settled cinematic shot: let the renderer recompute the pose from the ephemeris each
    /// frame (same path as launch compositions), with a slow drift over the stop.
    private func applyScenic(_ shot: ScenicShot, drift: Double) {
        guard let model else { return }
        model.viewer.focus = ScenicFraming.focus(of: shot)
        model.focus = model.viewer.focus
        model.viewer.fly = nil
        model.viewer.approachFly = nil
        model.viewer.customPose = nil
        model.viewer.scenicShot = shot
        model.viewer.scenicDrift = drift
        model.viewer.scenicCenterOnBody = true
    }

    private func seedOrbit(_ pose: CameraPose, focus: BodyID, keepLockedPose: Bool = false) {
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
        model.viewer.approachFly = nil
        if !keepLockedPose {
            model.viewer.customPose = nil
        }
    }
}

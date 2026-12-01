import Foundation
import QuartzCore
import simd
import AstroCore

/// Tour mode: a calm, automatic camera journey around every planet, moon and dwarf planet
/// in the catalog (35 stops with the current catalog). Each cycle visits every one of those
/// bodies once, in a fresh random order; when the cycle ends the tour shuffles again and
/// continues. UI bars stay hidden; a tap ends it. Simulation time runs at 1× (LIVE). Settled
/// views always look at a planet, moon or dwarf — never the Sun alone, the belt, or empty space.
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

/// One leg of the tour: a cinematic framing, or a planet/moon/dwarf stop.
enum TourLeg: Equatable {
    case scenic(ScenicShot)
    case stop(TourStop)

    /// One cycle: every catalog planet, moon and dwarf, each once, in random order.
    /// Scenic compositions are not mixed in, so a body is never skipped or repeated in a cycle.
    static func shuffledCourse() -> [TourLeg] {
        TourStop.tourBodies.map { TourLeg.stop($0) }.shuffled()
    }

    var focus: BodyID {
        switch self {
        case .scenic(let s): return ScenicFraming.focus(of: s)
        case .stop(let s): return s.focus
        }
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

    func start(course provided: [TourLeg]? = nil) {
        guard let model else { return }
        stop()
        model.viewer.mode = .heliocentric
        model.goLive()
        model.setRate(1)                     // orbital time: real time, current date
        model.showInfo = false
        course = provided ?? TourLeg.shuffledCourse()
        guard !course.isEmpty else { return }
        index = 0
        begin(course[0], flying: false)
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
        apply(TourFlight.interpolate(from: flyFrom!, to: flyTo!, t: debugFlyHold!), focus: to.focus)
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
            model.hideArrivalName()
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
            model.showArrivalName(for: leg.focus)
        }
        yaw0 = model.viewer.yaw
    }

    private func tick() {
        guard let model else { return }
        let now = CACurrentMediaTime()
        let st = Ephemeris.state(jd: model.viewer.clock.jd)
        let leg = course[index]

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
                stopStart = now   // 22 s hold starts on arrival, not when the fly began
                model.showArrivalName(for: leg.focus)
            } else {
                apply(TourFlight.interpolate(from: a, to: b, t: u), focus: leg.focus)
            }
        } else {
            // Settled: keep moving for the whole stop (constant-rate orbit + slight dolly),
            // always looking at the centred planet, moon or dwarf.
            let t = now - stopStart
            apply(settledPose(leg, state: st, t: t), focus: leg.focus)
        }

        if debugFlyHold == nil, stopStart > 0, now - stopStart >= Self.stopSeconds {
            index += 1
            if index >= course.count {
                // Loop: a new shuffle of every catalog body, avoiding an immediate repeat.
                let last = course.last
                var next = TourLeg.shuffledCourse()
                if let last, next.first == last, next.count > 1 {
                    next.append(next.removeFirst())
                }
                course = next
                index = 0
            }
            begin(course[index], flying: true)
        }
    }

    /// About 2° per second (~44° over a 22-second stop), never easing to a halt.
    private static let settledOrbitRate = 2.0 * .pi / 180

    private func settledPose(_ leg: TourLeg, state: EphemerisState, t: Double) -> CameraPose {
        let base: CameraPose
        let focusP: V3
        switch leg {
        case .scenic(let shot):
            base = ScenicFraming.tourPose(shot, state: state, drift: 0)
            focusP = state[ScenicFraming.focus(of: shot)]
        case .stop(let s):
            base = bodyArrivalPose(s, state: state)
            focusP = state[s.focus]
        }
        // Slow inward 12% plus a tiny continuous breath so distance never quite freezes.
        let dolly = 1 - 0.12 * (1 - exp(-t / 28)) + 0.02 * sin(t * 0.35)
        return Self.orbit(base, around: focusP, angle: t * Self.settledOrbitRate, dolly: dolly, up: base.up)
    }

    private static func orbit(_ pose: CameraPose, around focus: V3, angle: Double, dolly: Double, up: V3) -> CameraPose {
        var r = pose.position - focus
        var axis = length(up) > 1e-8 ? normalize(up) : V3(0, 0, 1)
        if length(r) < 1e-6 { return CameraPose(position: pose.position, lookAt: focus, up: axis) }
        if abs(dot(normalize(r), axis)) > 0.98 {
            axis = normalize(cross(axis, abs(axis.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)))
        }
        let c = cos(angle), s = sin(angle)
        r = r * c + cross(axis, r) * s + axis * dot(axis, r) * (1 - c)
        r = r * dolly
        return CameraPose(position: focus + r, lookAt: focus, up: axis)
    }

    private func pose(_ leg: TourLeg, state: EphemerisState, drift: Double) -> CameraPose {
        switch leg {
        case .scenic(let s):
            return ScenicFraming.tourPose(s, state: state, drift: drift)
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
        model.viewer.approachFly = nil
        model.viewer.customPose = nil
    }
}

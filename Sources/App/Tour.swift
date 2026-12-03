import Foundation
import QuartzCore
import simd
import AstroCore

/// Tour mode: a calm, automatic camera journey around every planet, moon and dwarf planet
/// in the catalog (35 stops with the current catalog). Each cycle visits every one of those
/// bodies once, in a fresh random order; when the cycle ends the tour shuffles again and
/// continues (avoiding an immediate repeat). UI bars stay hidden; a tap ends it. Simulation
/// time runs at 1× (LIVE). Settled views always look at a planet, moon or dwarf — never the
/// Sun alone, the belt, or empty space.
/// Stops start on the sunlit side (~30° phase). A moon is framed with its parent planet visible
/// behind it, leaning toward the Sun as far as that composition allows.
///
/// Between stops (and for picker / orbit-tap flights) the camera uses `ComfortFlight`: first a
/// turn in place toward the next body (≤ 40°/s, eased), then a straight flight to the predicted
/// arrival pose with the eyes on the destination and no roll: gentle departure, a fast middle
/// (up to ×16 per second on the destination's distance), gentle arrival; the speed is lowered
/// wherever the view would turn faster than 14°/s. Each stop frames
/// the whole body (Saturn with its rings) on its sunlit side. During the stop the camera drifts
/// in a very slow orbit and slight dolly (1.2°/s) that eases in after arrival and eases out
/// before departure. Poses are evaluated by the renderer every frame (even motion).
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

    /// Camera distance at arrival: the whole body fits on screen (see `ScenicFraming.tourStopFill`).
    func distanceKm(aspect: Double) -> Double {
        switch self {
        case .belt: return 1.9e9
        case .body(let id): return ScenicFraming.tourStopDistance(id, aspect: aspect)
        }
    }
}

/// One leg of the tour: a cinematic framing, or a planet/moon/dwarf stop.
enum TourLeg: Equatable {
    case scenic(ScenicShot)
    case stop(TourStop)

    /// Every catalog planet, moon and dwarf once, in a fresh random order.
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
    nonisolated static let stopSeconds = FlightTiming.defaultDwell
    private weak var model: AppModel?
    private var timer: Timer?
    private var index = 0
    private(set) var course: [TourLeg] = []
    private var stopStart: CFTimeInterval = 0
    private var yaw0 = 0.0
    /// The flight in progress.
    private var flight: ComfortFlight.Plan?
    private var flyStart: CFTimeInterval = 0

    init(model: AppModel) { self.model = model }

    var running: Bool { timer != nil }

    /// When true, the current fly is held at `debugFlyHold` (for mid-flight screenshots).
    var debugFlyHold: Double?

    func start(course provided: [TourLeg]? = nil, flyToFirst: Bool = true) {
        guard let model else { return }
        let st0 = Ephemeris.state(jd: model.viewer.clock.jd)
        let from0 = currentPose(state: st0)
        stop()
        model.showInfo = false
        course = provided ?? TourLeg.shuffledCourse()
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
        flight = nil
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
        let a = pose(from, state: st, drift: 0), b = pose(to, state: st, drift: 0)
        let plan = ComfortFlight.makePlan(from: a, to: b, arrivalJd: model.viewer.clock.jd,
                                          turnScale: FlightTiming.turnScale, travelScale: FlightTiming.travelScale)
        flight = plan
        flyStart = CACurrentMediaTime()
        debugFlyHold = min(max(progress, 0), 0.99)
        apply(plan.pose(progress: debugFlyHold!), focus: to.focus)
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
        if flying, let current = from ?? currentPose(state: st) {
            model.hideArrivalName()
            // The same planner as a picker flight: aim at the pose the body will have at
            // arrival, so the path is one straight line.
            let aspect = self.aspect
            let plan = ComfortFlight.plan(from: current, jd: model.viewer.clock.jd,
                                          daysPerSecond: model.viewer.clock.rate / 86_400,
                                          arrival: { jd in
                Self.legPose(leg, state: Ephemeris.state(jd: jd), aspect: aspect)
            }, turnScale: FlightTiming.turnScale, travelScale: FlightTiming.travelScale)
            flight = plan
            let start = CACurrentMediaTime()
            flyStart = start
            // First frame is the current pose (t = 0); never jump to the destination.
            apply(current, focus: model.viewer.focus)
            model.viewer.tourPlayer = { now, _ in plan.pose(at: now - start) }
        } else {
            flight = nil
            let dest = pose(leg, state: st, drift: 0)
            if case .scenic(let shot) = leg {
                applyScenic(shot, drift: 0)
            } else {
                apply(dest, focus: leg.focus)
                if case .stop = leg { seedOrbit(dest, focus: leg.focus) }
                startDwellPlayer(leg)
            }
            model.showArrivalName(for: leg.focus)
        }
        yaw0 = model.viewer.yaw
    }

    /// Body / scenic stops: 1× LIVE, heliocentric, no trails (the usual tour look).
    private func applyAtmosphere(for leg: TourLeg) {
        guard let model else { return }
        model.viewing = true
        model.showInfo = false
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

    private func tick() {
        guard let model else { return }
        let now = CACurrentMediaTime()
        let st = Ephemeris.state(jd: model.viewer.clock.jd)
        let leg = course[index]

        if let plan = flight {
            if let hold = debugFlyHold {
                apply(plan.pose(progress: hold), focus: leg.focus)
                return
            }
            let u = (now - flyStart) / max(plan.duration, 0.1)
            if u >= 1 {
                flight = nil
                // Arriving pose is settled(t: 0) == live dest; seed yaw/pitch without dropping
                // the locked pose, so the next frame cannot snap onto the orbit camera.
                let arrived = settledPose(leg, state: st, t: 0)
                apply(arrived, focus: leg.focus)
                if case .stop = leg { seedOrbit(arrived, focus: leg.focus, keepLockedPose: true) }
                if case .scenic(let shot) = leg { applyScenic(shot, drift: 0) }
                yaw0 = model.viewer.yaw
                stopStart = now   // the 22 s stay starts on arrival, not when the flight began
                startDwellPlayer(leg)
                model.showArrivalName(for: leg.focus)
            } else {
                // Director-side sample (for hand-offs); the renderer draws from the player.
                apply(plan.pose(at: now - flyStart), focus: leg.focus)
            }
        } else {
            // Settled: a slow eased orbit + slight dolly for the whole stop, always looking at
            // the centred planet, moon or dwarf (director-side sample; the renderer uses the player).
            let t = now - stopStart
            apply(settledPose(leg, state: st, t: t), focus: leg.focus)
        }

        if debugFlyHold == nil, flight == nil, stopStart > 0, now - stopStart >= FlightTiming.dwellSeconds {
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

    /// 1.2° per second at most (~23° over a 22-second stop): eases in from rest after the
    /// arrival and back to rest before the next turn, so there is no jolt at either end.
    nonisolated private static let settledOrbitRate = 1.2 * .pi / 180
    nonisolated private static let settledRampSeconds = 3.0
    /// Total inward dolly over the stop (fraction of the arrival distance).
    nonisolated private static let settledDolly = 0.06

    private var aspect: Double {
        let size = model?.viewer.viewSize ?? CGSize(width: 9, height: 19.5)
        return Double(max(size.width, 1) / max(size.height, 1))
    }

    private func settledPose(_ leg: TourLeg, state: EphemerisState, t: Double) -> CameraPose {
        Self.settledPose(leg, state: state, t: t, aspect: aspect)
    }

    /// Hand the settled drift to the renderer (evaluated every frame from the live ephemeris).
    private func startDwellPlayer(_ leg: TourLeg) {
        guard let model else { return }
        if case .scenic = leg { return }   // scenic stops are drawn from scenicShot
        let start = stopStart, aspect = self.aspect
        model.viewer.tourPlayer = { now, st in Self.settledPose(leg, state: st, t: now - start, aspect: aspect) }
    }

    nonisolated static func settledPose(_ leg: TourLeg, state: EphemerisState, t: Double, aspect: Double) -> CameraPose {
        let base: CameraPose
        let focusP: V3
        switch leg {
        case .scenic(let shot):
            base = ScenicFraming.tourPose(shot, state: state, drift: 0)
            focusP = state[ScenicFraming.focus(of: shot)]
        case .stop(let s):
            base = bodyArrivalPose(s, state: state, aspect: aspect)
            focusP = state[s.focus]
        }
        // Monotonic inward dolly (no breathing). One consistent orbit direction — never
        // a left-right sine sway. Moons orbit around the parent–moon line so the parent
        // stays in the background. Both follow the same eased progress.
        let dwell = FlightTiming.dwellSeconds
        let ramp = min(settledRampSeconds, dwell / 2)
        let full = max(dwell - ramp, 1e-6)
        let p = ComfortFlight.dwellProgress(t, total: dwell, ramp: ramp)
        let dolly = 1 - settledDolly * (p / full)
        let axis: V3
        if case .stop(let s) = leg, s != .belt {
            axis = ScenicFraming.tourStopOrbitAxis(id: s.focus, state: state)
        } else {
            axis = length(base.up) > 1e-8 ? base.up : V3(0, 0, 1)
        }
        let angle = p * settledOrbitRate
        return orbit(base, around: focusP, angle: angle, dolly: dolly, axis: axis)
    }

    nonisolated private static func orbit(_ pose: CameraPose, around focus: V3, angle: Double, dolly: Double, axis: V3) -> CameraPose {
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
        Self.legPose(leg, state: state, aspect: aspect, drift: drift)
    }

    nonisolated static func legPose(_ leg: TourLeg, state: EphemerisState, aspect: Double, drift: Double = 0) -> CameraPose {
        switch leg {
        case .scenic(let s):
            return ScenicFraming.tourPose(s, state: state, drift: drift)
        case .stop(let s):
            return bodyArrivalPose(s, state: state, aspect: aspect)
        }
    }

    /// Arrival view of a body (or the belt), used as the fly destination.
    /// Planets and dwarfs are framed from the sunlit side; moons keep their parent in the background.
    nonisolated static func bodyArrivalPose(_ s: TourStop, state: EphemerisState, aspect: Double) -> CameraPose {
        if s == .belt {
            let p = state[.sun]
            let dist = s.distanceKm(aspect: 1)
            let pole = V3(0, 0, 1)
            let face = normalize(V3(1, 0.2, 0.4))
            let right = normalize(cross(face, pole))
            let up = normalize(cross(right, face))
            return CameraPose(position: p + face * dist, lookAt: p, up: up)
        }
        return ScenicFraming.tourStopPose(id: s.focus, state: state, distanceKm: s.distanceKm(aspect: aspect))
    }

    private func currentPose(state: EphemerisState) -> CameraPose? {
        guard let model else { return nil }
        // Same sources as the renderer, so a tour/picker handoff never starts from a
        // reconstructed orbit camera that disagrees with the on-screen pose.
        let now = CACurrentMediaTime()
        if let p = model.viewer.approachPose(now: now) { return p }
        // The pose the renderer is drawing right now (not the director's 30 Hz sample).
        if let player = model.viewer.tourPlayer { return player(now, state) }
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
        model.viewer.approachFly = nil
        if !keepLockedPose {
            model.viewer.customPose = nil
        }
    }
}

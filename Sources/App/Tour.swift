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
/// Between stops the camera flies with a slow ease-in-out (slow departure and slow arrival, no
/// abrupt speed changes) so the next body is visible from far away and settles gradually. The flight starts on the exact
/// current camera pose and lands on the next stop's live arrival with no jump. At every stop the
/// camera keeps moving in one direction — a constant-rate orbit and a monotonic inward dolly —
/// so the view is never frozen and never oscillates left/right.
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
        model?.viewer.clearTourCamera()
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
        let fromKind = kind(from)
        let toKind = kind(to)
        flyFrom = TourCamera.settledPose(fromKind, state: st, elapsed: 0)
        flyTo = TourCamera.arrivalPose(toKind, state: st)
        flyStart = CACurrentMediaTime()
        flyDuration = TourFlight.duration(from: flyFrom!, to: flyTo!)
        debugFlyHold = min(max(progress, 0), 0.99)
        model.viewer.beginTourFly(from: flyFrom!, to: toKind, start: flyStart,
                                  duration: flyDuration, hold: debugFlyHold)
        model.focus = to.focus
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { _ in
            Task { @MainActor [weak self] in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func begin(_ leg: TourLeg, flying: Bool) {
        guard let model else { return }
        let now = CACurrentMediaTime()
        stopStart = now
        let st = Ephemeris.state(jd: model.viewer.clock.jd)
        let destKind = kind(leg)
        let dest = TourCamera.arrivalPose(destKind, state: st)
        if flying, let current = currentPose(state: st, now: now) {
            model.hideArrivalName()
            flyFrom = current
            flyTo = dest
            flyStart = now
            flyDuration = TourFlight.duration(from: current, to: dest)
            // Start the flight on the exact pose last shown (or the just-computed
            // settled pose). The renderer re-anchors the destination each frame.
            model.viewer.beginTourFly(from: current, to: destKind, start: now,
                                      duration: flyDuration)
        } else {
            flyFrom = nil
            flyTo = nil
            model.viewer.beginTourSettled(destKind, at: now)
            model.focus = destKind.focus
            model.showArrivalName(for: leg.focus)
        }
        yaw0 = model.viewer.yaw
    }

    private func tick() {
        guard let model else { return }
        let now = CACurrentMediaTime()
        let leg = course[index]

        if debugFlyHold != nil {
            // Held mid-flight for a screenshot; the renderer evaluates the held pose.
            return
        }

        if flyFrom != nil {
            let u = (now - flyStart) / max(flyDuration, 0.1)
            if u >= 1 {
                flyFrom = nil
                flyTo = nil
                stopStart = now   // 22 s hold starts on arrival, not when the fly began
                model.viewer.beginTourSettled(kind(leg), at: now)
                model.focus = leg.focus
                yaw0 = model.viewer.yaw
                model.showArrivalName(for: leg.focus)
            }
            // While u < 1 the renderer keeps evaluating the fly from the same
            // ephemeris used to place the bodies (live destination, exact start).
        }
        // Settled motion is also evaluated in the renderer each frame.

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

    private func kind(_ leg: TourLeg) -> TourStopKind {
        switch leg {
        case .scenic(let shot):
            return .scenic(shot)
        case .stop(let s):
            if s == .belt { return .belt(distanceKm: s.distanceKm) }
            return .body(s.focus, distanceKm: s.distanceKm)
        }
    }

    /// Current on-screen tour pose (last rendered, or evaluated from this state).
    private func currentPose(state: EphemerisState, now: CFTimeInterval) -> CameraPose? {
        guard let model else { return nil }
        if let last = model.viewer.lastTourPose { return last }
        if let p = model.viewer.tourPose(state: state, now: now) { return p }
        if let p = model.viewer.customPose { return p }
        if let shot = model.viewer.scenicShot {
            return ScenicFraming.tourPose(shot, state: state, drift: model.viewer.scenicDrift)
        }
        let focus = state[model.viewer.focus]
        let yaw = model.viewer.yaw, pitch = model.viewer.pitch, d = model.viewer.distanceKm
        let dirScene = V3(cos(pitch) * sin(yaw), sin(pitch), cos(pitch) * cos(yaw))
        let dirEcl = V3(dirScene.x, -dirScene.z, dirScene.y)
        return CameraPose(position: focus + dirEcl * d, lookAt: focus, up: V3(0, 0, 1))
    }
}

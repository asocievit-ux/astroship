import simd
import Foundation
import SwiftUI
import AstroCore

/// Time-speed steps: simulated seconds per real second.
enum SpeedSteps {
    static let values: [Double] = [1, 60, 3_600, 86_400, 604_800, 2_629_800, 31_557_600, 315_576_000]
    static func label(_ rate: Double) -> String {
        if rate == 0 { return L("speed.paused") }
        let a = abs(rate)
        let sign = rate < 0 ? "−" : ""
        let unit: String
        switch a {
        case ..<2: unit = L("speed.realtime")
        case ..<3_000: unit = L("speed.minPerSec")
        case ..<80_000: unit = L("speed.hourPerSec")
        case ..<600_000: unit = L("speed.dayPerSec")
        case ..<2_000_000: unit = L("speed.weekPerSec")
        case ..<30_000_000: unit = L("speed.monthPerSec")
        case ..<300_000_000: unit = L("speed.yearPerSec")
        default: unit = L("speed.decadePerSec")
        }
        return sign + unit
    }
}

struct BodyInfo {
    var id: BodyID
    var distanceSunKm: Double
    var distanceEarthKm: Double
    var orbitalSpeed: Double      // km/s around its parent (Sun for planets)
    var galacticSpeed: Double     // km/s relative to the galactic centre
    var periodDays: Double?
}

/// What the tornado menu selects: galactic helix trails, Sun-centred ellipses, or no lines.
enum OrbitDisplay: Int {
    case solar = 0
    case helix = 1
    case none = 2

    var titleKey: String {
        switch self {
        case .helix: return "frame.helix"
        case .solar: return "frame.solarOrbit"
        case .none: return "frame.noOrbit"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let viewer = ViewerState()
    lazy var renderer: SolarRenderer = {
        let r = SolarRenderer(state: viewer)
        r.onSnapshot = { [weak self] st in self?.snapshot(st) }
        return r
    }()

    @Published var dateText = ""
    /// visionOS: the immersive orrery is open.
    @Published var immersiveOpen = false
    /// visionOS: the main window was closed so the full immersive space is not blocked by it.
    private var mainWindowClosedForImmersion = false

    func closeMainWindowForImmersion() {
        mainWindowClosedForImmersion = true
    }

    /// Reopen the main window once, if immersion closed it. Safe to call from several exit paths.
    func restoreMainWindowAfterImmersion(_ open: () -> Void) {
        guard mainWindowClosedForImmersion else { return }
        mainWindowClosedForImmersion = false
        open()
    }
    /// Screenshot run that should open the immersive space on launch (visionOS).
    private(set) var immersiveShot = false
    @Published var isLive = true
    @Published var rate: Double = 1
    @Published var paused = false
    @Published var focus: BodyID = .earth
    @Published var info: BodyInfo?
    @Published var mode: FrameMode = .heliocentric {
        didSet {
            viewer.mode = mode; UserDefaults.standard.set(mode.rawValue, forKey: "frameMode")
            // One "Orbits" switch in Settings: each mode starts from its own default when entered
            // (galactic helix trails on, heliocentric orbit ellipses off); the user can flip it within a mode.
            if mode != oldValue {
                if mode == .galactic { options.trails = true } else { options.orbits = false }
            }
        }
    }
    @Published var options = DisplayOptions() {
        didSet { viewer.options = options; saveOptions() }
    }
    @Published var showGalaxy = false
    @Published var showPicker = false
    @Published var showSettings = false
    @Published private(set) var touring = false
    lazy var tour = TourDirector(model: self)
    @Published var showMusic = false   // Settings > Music pushed (screenshot mode)
    @Published var showOrbitMenu = false
    @Published var orbitDisplay: OrbitDisplay = .solar
    @Published var showInfo = true
    /// Viewing mode: every bar and card hidden, only the scene. Any tap brings the controls back.
    @Published var viewing = false
    /// Brief on-screen note shown when Sleep mode starts (about 3 seconds, then fades).
    @Published var sleepMessageVisible = false
    private var sleepMessageTask: Task<Void, Never>?
    /// Subtle top-leading body name shown on arrival (tour and picker), then faded out.
    @Published var arrivalName = ""
    @Published var arrivalNameVisible = false
    private var arrivalNameTask: Task<Void, Never>?
    /// Km travelled through the galaxy since the app was opened (real time).
    @Published var travelledKm = 0.0
    private let openedAt = Date()
    private var rateBeforePause: Double = 1
    private(set) var interacted = false
    /// Screenshot runs only: show SceneKit's fps / frame-time statistics.
    private(set) var debugStats = false

    init() {
        if let m = FrameMode(rawValue: UserDefaults.standard.integer(forKey: "frameMode")) { mode = m }
        loadOptions()
        viewer.mode = mode
        viewer.options = options
        dateText = Fmt.twoLineDate(AstroTime.date(julian: viewer.clock.jd))
        // The date pill normally follows the renderer's snapshots; if none arrive (rendering paused,
        // a slow first frame), keep it ticking from the clock so it is never blank.
        dateTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, Date().timeIntervalSince(self.lastSnapshotAt) > 0.9 else { return }
                self.dateText = Fmt.twoLineDate(AstroTime.date(julian: self.viewer.clock.jd))
                self.isLive = self.viewer.clock.isLive
            }
        }
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-shot"), i + 1 < args.count {
            applyScreenshot(args[i + 1])
        } else {
            applyColdStart()
            restoreOrbitDisplay()
        }
    }

    /// Opening view on every cold start: the whole solar system sailing through the Milky Way.
    /// Galactic frame, camera ahead of the Sun looking back along its path so the planets' helical
    /// trails recede into the distance, and time running at one month per second.
    func applyOpeningView() {
        clearLockedCamera()
        mode = .galactic
        viewer.mode = .galactic
        if !options.trails { options.trails = true }   // the opening view is all about the trails
        viewer.focus = .sun; focus = .sun
        viewer.distanceKm = ScenicFraming.helixOpeningDistanceKm
        let (yaw, pitch) = ScenicFraming.helixOpeningAngles()
        viewer.yaw = yaw; viewer.pitch = pitch
        setRate(Self.openingRate)
        showInfo = false            // clean galaxy view at launch; tapping a body opens its card
        viewing = true              // launch in viewing mode: only the scene; a tap brings the controls back
    }

    static let openingRate = 2_629_800.0          // 1 month per second


    /// First install: the galactic overview (month-per-second). Later launches: a random scenic
    /// composition at real time (1×, LIVE, current date), never repeating the last one.
    /// On every launch the bars stay hidden until the user taps the scene.
    func applyColdStart() {
        let d = UserDefaults.standard
        let first = d.object(forKey: "launch.hasOpened") == nil
        d.set(true, forKey: "launch.hasOpened")
        if first {
            applyOpeningView()
        } else {
            applyRandomLaunch()
        }
        viewing = true
        showInfo = false
    }

    func applyRandomLaunch() {
        let d = UserDefaults.standard
        let last = d.string(forKey: "launch.lastShot")
        var pool = ScenicFraming.launchShots
        if let last { pool.removeAll { $0.rawValue == last } }
        if pool.isEmpty { pool = ScenicFraming.launchShots }
        let shot = pool.randomElement()!
        d.set(shot.rawValue, forKey: "launch.lastShot")
        applyLaunchComposition(shot)
        // Same subtle top-leading name as a tour/picker arrival; chrome stays hidden.
        showArrivalName(for: ScenicFraming.focus(of: shot), visibleFor: 5)
    }

    /// 2nd+ launch (and launch screenshots): the named composition at 1× LIVE, chrome hidden
    /// until the first tap — same as the first-launch galactic overview. The featured body's
    /// name is shown by `applyRandomLaunch` (not by this method, so screenshot backgrounds stay clean).
    func applyLaunchComposition(_ shot: ScenicShot) {
        clearLockedCamera()
        mode = .heliocentric
        if !options.belt { options.belt = true }
        options.orbits = false
        viewer.scenicShot = shot
        viewer.focus = ScenicFraming.focus(of: shot)
        focus = viewer.focus
        goLive()
        setRate(1)
        showInfo = false
        viewing = true
    }

    func clearLockedCamera() {
        viewer.sleepFraming = false
        viewer.scenicShot = nil
        viewer.scenicDrift = 0
        viewer.scenicCenterOnBody = false
        viewer.customPose = nil
        viewer.approachFly = nil
        viewer.clearFollowLock()
    }

    /// Sleep timer: stop / restart SceneKit rendering (the simulated clock keeps its own time).
    func setRendering(_ on: Bool) {
        guard let v = renderer.view else { return }
        v.isPlaying = on
        v.rendersContinuously = on
        if on { applyFrameBudget() }
    }

    /// Tour targets a stable 30 fps (60 was often missed and felt uneven). 2× MSAA
    /// during the tour cuts fill-rate vs the usual 4×.
    func applyFrameBudget() {
        guard let v = renderer.view else { return }
        let tour = touring
        v.preferredFramesPerSecond = tour ? 30 : 60
        v.antialiasingMode = tour ? .multisampling2X : .multisampling4X
        viewer.tourPerformance = tour
    }

    /// Tap on the 3D view: a body, or a drawn orbit / helix trail, flies there with the
    /// same flight as the body list. Returns false if nothing is near.
    ///
    /// Build 38 fix (orbit taps did nothing): the old path let the focused body's large hit
    /// zone swallow taps on nearby orbit lines, dropped every line vertex behind the camera
    /// (so a close-up orbit running past the camera had no hittable piece), ignored helix
    /// trails, and re-selecting the focused body after zooming away was a silent no-op.
    @discardableResult
    func handleTap(at p: CGPoint) -> Bool {
        guard let id = tapTarget(at: p) else { return false }
        select(id)
        return true
    }

    func tapTarget(at p: CGPoint) -> BodyID? {
        let body = TapPicker.pickScored(at: p, markers: viewer.markers, focus: viewer.focus)
        if let body, body.direct { return body.id }
        var lineId: BodyID?
        var lineD = OrbitHit.slop
        if !touring {
            let tap = SIMD2(Double(p.x), Double(p.y))
            let size = viewer.viewSize
            for (id, line) in viewer.tapLines {
                for piece in renderer.screenPieces(line, viewSize: size) {
                    let d = OrbitHit.distance(tap: tap, polyline: piece)
                    if d < lineD { lineD = d; lineId = id }
                }
            }
        }
        if let lineId {
            if let body, body.id != viewer.focus, Double(body.score) < lineD { return body.id }
            return lineId
        }
        return body?.id
    }

    /// Screenshots: a point on the middle of the longest visible piece of `id`'s line.
    private func screenPointOnLine(_ id: BodyID) -> CGPoint? {
        guard let line = viewer.tapLines[id] else { return nil }
        let size = viewer.viewSize
        let w = Double(size.width), h = Double(size.height)
        var inside: [SIMD2<Double>] = []
        for piece in renderer.screenPieces(line, viewSize: size) {
            for q in piece where q.x > 40 && q.x < w - 40 && q.y > 120 && q.y < h - 160 {
                inside.append(q)
            }
        }
        guard !inside.isEmpty else { return nil }
        let q = inside[inside.count / 2]
        return CGPoint(x: q.x, y: q.y)
    }

    func noteInteraction() { interacted = true }

    // MARK: Tour

    private var optionsBeforeTour: DisplayOptions?
    private var orbitDisplayBeforeTour: OrbitDisplay?

    func startTour(course: [TourLeg]? = nil, flyToFirst: Bool = true) {
        // Capture the on-screen pose first. Clearing the lock before start() would
        // reconstruct an orbit-camera departure and jump the view.
        showOrbitMenu = false
        viewing = true           // hide every bar and card, like viewing mode
        showInfo = false
        touring = true
        optionsBeforeTour = options
        orbitDisplayBeforeTour = orbitDisplay
        tour.start(course: course, flyToFirst: flyToFirst)   // nil → shuffled bodies
        // Belt-and-suspenders: if start() returned early (weak model during init),
        // still lock the first cinematic shot so the opening is not the orbit camera.
        if let first = tour.course.first, case .scenic(let shot) = first,
           viewer.scenicShot == nil, viewer.customPose == nil {
            viewer.scenicShot = shot
            viewer.scenicCenterOnBody = true
            viewer.focus = ScenicFraming.focus(of: shot)
            focus = viewer.focus
        }
        // Trails / rate / frame mode for the first leg are applied by TourDirector.begin.
        options.orbits = false
        options.trails = false
        options.belt = true
        options.comets = true
        applyFrameBudget()
    }

    /// A tap (or the sleep timer) ends the tour. Finished tours return to the opening view.
    /// Time is already 1× LIVE during the tour; an early exit leaves it that way.
    func endTour(finished: Bool = false, restoreControls: Bool = true) {
        guard touring else { return }
        if let pose = viewer.customPose {
            seedOrbit(from: pose, focus: viewer.focus)
        } else if let shot = viewer.scenicShot {
            let st = Ephemeris.state(jd: viewer.clock.jd)
            let pose = viewer.scenicCenterOnBody
                ? ScenicFraming.tourPose(shot, state: st, drift: viewer.scenicDrift)
                : ScenicFraming.pose(shot, state: st, drift: viewer.scenicDrift)
            seedOrbit(from: pose, focus: ScenicFraming.focus(of: shot))
        }
        tour.stop()
        touring = false
        hideArrivalName()
        // Don't leave the user at the opening's 1 month/s if they tapped out there.
        if abs(viewer.clock.rate - Self.openingRate) < 1 {
            goLive()
            setRate(1)
        }
        viewer.customPose = nil
        viewer.scenicShot = nil
        viewer.scenicDrift = 0
        viewer.scenicCenterOnBody = false
        if let o = optionsBeforeTour { options = o; optionsBeforeTour = nil }
        if finished {
            applyOpeningView()
        } else {
            viewing = !restoreControls
        }
        // Restore the exact pre-tour orbit display (helix / solar / none). Do this after
        // applyOpeningView so a finished tour cannot leave the user on forced heliocentric
        // ellipses, and so frameMode / orbitDisplay are not overwritten.
        if let d = orbitDisplayBeforeTour {
            orbitDisplayBeforeTour = nil
            setOrbitDisplay(d)
        }
        applyFrameBudget()
    }

    func select(_ id: BodyID) {
        if touring { endTour(finished: false) }
        showOrbitMenu = false
        hideArrivalName()
        // Capture the current (possibly locked) pose, then fly a rocket-nose approach
        // that eases out to the wide picker framing. Do not snap via releaseLockedCamera first.
        viewer.beginApproach(to: id)
        focus = id
        showInfo = true
    }

    // MARK: Sleep mode

    /// Settings > Sleep: close Settings, settle on the Saturn-looking-inward view, run time at 1×
    /// (now / LIVE), start "Revelation of the Misty Planet" then continue the playlist, start the
    /// persisted sleep timer (music fades, the device may auto-lock; the app does not call exit()),
    /// and show a short on-screen note.
    func startSleepMode(showMessage: Bool = true, holdMessage: Bool = false) {
        endTour(restoreControls: false)
        clearLockedCamera()
        showSettings = false
        showMusic = false
        showPicker = false
        showOrbitMenu = false
        showGalaxy = false
        showInfo = false
        viewing = true
        mode = .heliocentric
        if !options.belt { options.belt = true }
        options.orbits = false
        viewer.focus = .saturn
        focus = .saturn
        viewer.sleepFraming = true
        goLive()
        setRate(1)
        let music = AmbientMusic.shared
        music.repeatOne = false
        if let t = music.tracks.first(where: { $0.id == "bgm4" }) {
            music.play(t)
        } else {
            music.setEnabled(true)
        }
        SleepTimer.shared.start()
        presentSleepMessage(show: showMessage, hold: holdMessage)
    }

    func dismissSleepMessage() {
        sleepMessageTask?.cancel()
        sleepMessageTask = nil
        if sleepMessageVisible {
            withAnimation(.easeOut(duration: 0.4)) { sleepMessageVisible = false }
        }
    }

    /// Drop the locked Saturn pose, seeding the orbit camera so the view does not jump. The sleep
    /// timer and music keep running.
    func releaseLockedCamera() {
        if let (pose, id) = viewer.cancelApproach() {
            seedOrbit(from: pose, focus: id)
        } else if let pose = viewer.followPose() {
            seedOrbit(from: pose, focus: viewer.focus)
        }
        if viewer.scenicShot != nil || viewer.customPose != nil {
            if let shot = viewer.scenicShot {
                let st = Ephemeris.state(jd: viewer.clock.jd)
                let pose = viewer.customPose ?? (viewer.scenicCenterOnBody
                    ? ScenicFraming.tourPose(shot, state: st)
                    : ScenicFraming.pose(shot, state: st))
                seedOrbit(from: pose, focus: ScenicFraming.focus(of: shot))
            } else if let pose = viewer.customPose {
                seedOrbit(from: pose, focus: focus)
            }
            viewer.scenicShot = nil
            viewer.scenicDrift = 0
            viewer.scenicCenterOnBody = false
            viewer.customPose = nil
        }
        releaseSleepFraming()
    }

    private func seedOrbit(from pose: CameraPose, focus: BodyID) {
        let st = Ephemeris.state(jd: viewer.clock.jd)
        let rel = Frames.eclToScene * (pose.position - st[focus])
        let d = length(rel)
        viewer.focus = focus
        self.focus = focus
        viewer.distanceKm = max(d, ViewerState.minDistance(focus))
        if d > 1e-6 {
            viewer.pitch = asin(max(-1, min(1, rel.y / d)))
            viewer.yaw = atan2(rel.x, rel.z)
        }
        viewer.approachFly = nil
        viewer.clearFollowLock()
    }

    func releaseSleepFraming() {
        guard viewer.sleepFraming else { return }
        let st = Ephemeris.state(jd: viewer.clock.jd)
        let pose = SleepFraming.pose(sun: st[.sun], saturn: st[.saturn])
        let rel = Frames.eclToScene * (pose.position - st[.saturn])
        let d = length(rel)
        viewer.focus = .saturn
        focus = .saturn
        viewer.distanceKm = max(d, ViewerState.minDistance(.saturn))
        if d > 1e-6 {
            viewer.pitch = asin(max(-1, min(1, rel.y / d)))
            viewer.yaw = atan2(rel.x, rel.z)
        }
        viewer.approachFly = nil
        viewer.clearFollowLock()
        viewer.sleepFraming = false
    }

    private func presentSleepMessage(show: Bool, hold: Bool) {
        sleepMessageTask?.cancel()
        guard show else { sleepMessageVisible = false; return }
        sleepMessageVisible = true
        guard !hold else { return }
        sleepMessageTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.8)) { sleepMessageVisible = false }
        }
    }

    /// Top-bar tornado menu: helical trails, Sun-centred ellipses, or no orbit lines.
    func setOrbitDisplay(_ display: OrbitDisplay) {
        orbitDisplay = display
        UserDefaults.standard.set(display.rawValue, forKey: "orbitDisplay")
        switch display {
        case .helix:
            mode = .galactic
            options.trails = true
        case .solar:
            mode = .heliocentric
            options.orbits = true
        case .none:
            options.orbits = false
            options.trails = false
        }
        showOrbitMenu = false
    }

    /// Restore a persisted "no orbits" choice after a cold start without changing the launch framing.
    private func restoreOrbitDisplay() {
        let d = UserDefaults.standard
        if d.object(forKey: "orbitDisplay") != nil,
           let saved = OrbitDisplay(rawValue: d.integer(forKey: "orbitDisplay")) {
            orbitDisplay = saved
            if saved == .none {
                options.orbits = false
                options.trails = false
            }
        } else {
            orbitDisplay = (mode == .galactic) ? .helix : .solar
        }
    }

    /// Brief, soft body name in the top leading corner on arrival. `hold` keeps it for screenshots.
    /// `visibleFor` is how long it stays up (tour default 3.2 s; 2nd+ launch uses 5 s).
    /// `dismissInfoAfter` also hides the info card that many seconds after arrival (picker flights).
    func showArrivalName(for id: BodyID, hold: Bool = false, visibleFor: Double? = nil,
                         dismissInfoAfter: Double? = nil) {
        arrivalNameTask?.cancel()
        arrivalName = id.localizedName
        withAnimation(.easeIn(duration: 0.7)) { arrivalNameVisible = true }
        guard !hold else { return }
        let wait = dismissInfoAfter ?? visibleFor ?? 3.2
        arrivalNameTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(wait, 0.2) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.8)) { arrivalNameVisible = false }
            if dismissInfoAfter != nil {
                withAnimation(.easeOut(duration: 0.35)) { showInfo = false }
            }
        }
    }

    func hideArrivalName() {
        arrivalNameTask?.cancel()
        arrivalNameTask = nil
        if arrivalNameVisible {
            withAnimation(.easeOut(duration: 0.4)) { arrivalNameVisible = false }
        }
    }

    // MARK: Time

    func play() {
        if paused { setRate(rateBeforePause == 0 ? 1 : rateBeforePause) }
    }
    func togglePause() {
        if paused { play() } else { rateBeforePause = rate; setRate(0) }
    }
    func faster() { step(+1) }
    func slower() { step(-1) }
    func goLive() {
        viewer.clock.goLive()
        rate = 1; paused = false
    }

    private func step(_ dir: Int) {
        // Signed ladder: ... -yr, -mo, ..., -1, +1, ..., +10yr
        let ladder = SpeedSteps.values.reversed().map { -$0 } + SpeedSteps.values
        let current = paused ? rateBeforePause : rate
        let idx = ladder.firstIndex(where: { $0 >= current - 1e-9 }) ?? ladder.count - 1
        let next = ladder[min(max(idx + dir, 0), ladder.count - 1)]
        setRate(next)
    }

    func setRate(_ r: Double) {
        viewer.clock.rate = r
        rate = r
        paused = r == 0
    }

    // MARK: Snapshot (main thread, ~4 Hz)

    private var dateTimer: Timer?
    private var lastSnapshotAt = Date.distantPast

    private func snapshot(_ st: EphemerisState) {
        lastSnapshotAt = Date()
        dateText = Fmt.twoLineDate(AstroTime.date(julian: st.jd))
        isLive = viewer.clock.isLive
        let jd = st.jd
        if jd <= AstroTime.minJD + 1 || jd >= AstroTime.maxJD - 1, rate != 0 { setRate(0) }
        travelledKm = Date().timeIntervalSince(openedAt) * GalacticMotion.speed
        let id = viewer.focus
        let body = Catalog.body(id)
        let dt = 0.01
        let p0 = Ephemeris.relativeToParent(id, jd: jd - dt), p1 = Ephemeris.relativeToParent(id, jd: jd + dt)
        let orbital = length(p1 - p0) / (2 * dt * 86_400)
        let h0 = Ephemeris.position(id, jd: jd - dt), h1 = Ephemeris.position(id, jd: jd + dt)
        let helioV = (h1 - h0) / (2 * dt * 86_400)
        let gal = length(helioV + GalacticMotion.velocityEcliptic)
        info = BodyInfo(id: id, distanceSunKm: length(st[id]), distanceEarthKm: length(st[id] - st[.earth]),
                        orbitalSpeed: body.kind == .star ? 0 : orbital, galacticSpeed: gal,
                        periodDays: Catalog.periodDays(id, jd: jd))
        if focus != id { focus = id }
        if let arrived = viewer.takePendingArrival() {
            // Info card was opened at select-time; it and the name fade 2 s after arrival.
            // Tapping the body again sets showInfo = true and cancels this task.
            showArrivalName(for: arrived, dismissInfoAfter: 2)
        }
    }

    // MARK: Options persistence

    private func saveOptions() {
        let d = UserDefaults.standard
        d.set(options.labels, forKey: "opt.labels"); d.set(options.orbits, forKey: "opt.orbits")
        d.set(options.trails, forKey: "opt.trails"); d.set(options.moons, forKey: "opt.moons")
        d.set(options.dwarfs, forKey: "opt.dwarfs"); d.set(options.comets, forKey: "opt.comets")
        d.set(options.belt, forKey: "opt.belt")
    }

    private func loadOptions() {
        let d = UserDefaults.standard
        if d.object(forKey: "opt.labels") != nil {
            options = DisplayOptions(labels: d.bool(forKey: "opt.labels"), orbits: d.bool(forKey: "opt.orbits"),
                                     trails: d.bool(forKey: "opt.trails"), moons: true,   // moons and dwarf
                                     dwarfs: true, comets: true, belt: true)
        }
        forceCometsAndBeltOn()
    }

    /// Comets and the asteroid belt are always visible (the old Settings toggles are gone).
    private func forceCometsAndBeltOn() {
        if !options.comets || !options.belt {
            options.comets = true
            options.belt = true
        }
    }

    // MARK: Simulator screenshots (launch argument "-shot <name>")

    private func applyScreenshot(_ name: String) {
        AdGate.disabledForScreenshots = true
        switch name {
        case "earth":
            viewer.focus = .earth; focus = .earth
            viewer.distanceKm = 26_000; viewer.yaw = 2.2; viewer.pitch = 0.25
        case "saturn":
            viewer.focus = .saturn; focus = .saturn
            viewer.distanceKm = 420_000; viewer.yaw = 0.9; viewer.pitch = 0.35
        case "inner":
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 5.5e8; viewer.yaw = 0.4; viewer.pitch = 0.9
            mode = .heliocentric
        case "galactic":
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 2.2e9; viewer.yaw = 1.9; viewer.pitch = 0.45
            mode = .galactic
        case "helix":
            applyOpeningView()
            viewing = false
            setOrbitDisplay(.helix)
            return
        case "solarorbit":
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 1.25e9
            viewer.yaw = 0.45
            viewer.pitch = 0.72
            viewing = false
            showInfo = false
            setOrbitDisplay(.solar)
            return
        case "orbitmenu":
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 1.25e9
            viewer.yaw = 0.45
            viewer.pitch = 0.72
            viewing = false
            showInfo = false
            setOrbitDisplay(.solar)
            showOrbitMenu = true
            return
        case "orbitnone":
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 1.25e9
            viewer.yaw = 0.45
            viewer.pitch = 0.72
            viewing = false
            showInfo = false
            setOrbitDisplay(.none)
            return
        case "orbitmenunone":
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 1.25e9
            viewer.yaw = 0.45
            viewer.pitch = 0.72
            viewing = false
            showInfo = false
            setOrbitDisplay(.none)
            showOrbitMenu = true
            return
        case "orbitclose":
            // Close-up of a Sun-centred (Earth) orbit curve, looking along the path
            // far from the planet itself — this is where chords used to look polygonal.
            viewing = true
            showInfo = false
            setOrbitDisplay(.solar)
            mode = .heliocentric
            viewer.mode = .heliocentric
            let jd = viewer.clock.jd
            let period = Catalog.periodDays(.earth, jd: jd) ?? 365.25
            let p = Ephemeris.relativeToParent(.earth, jd: jd + period * 0.18)
            let p2 = Ephemeris.relativeToParent(.earth, jd: jd + period * 0.18 + 0.01)
            var tangent = p2 - p
            if length(tangent) < 1 { tangent = V3(0, 1, 0) }
            tangent = normalize(tangent)
            let outward = normalize(p)
            let cam = p + outward * 18_000 - tangent * 55_000
            let look = p
            let pose = CameraPose(position: cam, lookAt: look, up: V3(0, 0, 1))
            seedOrbit(from: pose, focus: .sun)
            setRate(1)
            return
        case "orbitsaturn", "orbitneptune":
            // Close-up of a giant's own orbit leaving the planet — used to jitter
            // (Float32 cancellation) or show sharp corners.
            let id: BodyID = name == "orbitneptune" ? .neptune : .saturn
            viewing = true
            showInfo = false
            setOrbitDisplay(.solar)
            mode = .heliocentric
            viewer.mode = .heliocentric
            if !options.belt { options.belt = true }
            let jd = viewer.clock.jd
            let p = Ephemeris.position(id, jd: jd)
            let p2 = Ephemeris.position(id, jd: jd + 0.2)
            var tangent = p2 - p
            if length(tangent) < 1 { tangent = V3(0, 1, 0) }
            tangent = normalize(tangent)
            let outward = length(p) > 1 ? normalize(p) : V3(1, 0, 0)
            let dist: Double = id == .neptune ? 280_000 : 480_000
            let cam = p + outward * (dist * 0.35) + tangent * (dist * 0.85)
            let pose = CameraPose(position: cam, lookAt: p, up: V3(0, 0, 1))
            seedOrbit(from: pose, focus: id)
            setRate(1)
            return
        case "beltfar":
            // Far heliocentric overview (~53 AU); the 1.0.0 belt is hidden beyond 40 AU.
            viewing = true
            showInfo = false
            setOrbitDisplay(.solar)
            mode = .heliocentric
            viewer.mode = .heliocentric
            options.belt = true
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 8.0e9
            viewer.yaw = 0.45
            viewer.pitch = 0.72
            setRate(1)
            return
        case "moonparent":
            // Picker/tour arrival at Phobos with Mars clearly visible behind it.
            viewing = true
            showInfo = false
            mode = .heliocentric
            options.orbits = false
            options.trails = false
            let st = Ephemeris.state(jd: viewer.clock.jd)
            let d = ViewerState.arrivalDistance(.phobos, viewSize: viewer.viewSize)
            let pose = ScenicFraming.tourStopPose(id: .phobos, state: st, distanceKm: d)
            seedOrbit(from: pose, focus: .phobos)
            setRate(1)
            showArrivalName(for: .phobos, hold: true)
            return
        case "tourname":

            // Settled tour stop, UI hidden, arrival name held in the top leading corner.
            startTour(course: [.scenic(.jupiter)], flyToFirst: false)
            viewing = true
            showArrivalName(for: .jupiter, hold: true)
            return
        case "tourmoon":
            // Tour stop of Io, framed with Jupiter visible behind it, name held, chrome hidden.
            startTour(course: [.stop(.body(.io))], flyToFirst: false)
            viewing = true
            showArrivalName(for: .io, hold: true)
            return
        case "pickmoon":
            // Picker arrival at Io, Jupiter visible behind, name held, bars on.
            viewing = false
            showInfo = false
            mode = .heliocentric
            options.orbits = false
            options.trails = false
            let st = Ephemeris.state(jd: viewer.clock.jd)
            let d = ViewerState.arrivalDistance(.io, viewSize: viewer.viewSize)
            let pose = ScenicFraming.tourStopPose(id: .io, state: st, distanceKm: d)
            seedOrbit(from: pose, focus: .io)
            setRate(1)
            showArrivalName(for: .io, hold: true)
            return
        case "launchmoon":
            // 2nd+ launch of a featured moon (Titan) with Saturn behind, name held, chrome hidden.
            applyLaunchComposition(.titan)
            showArrivalName(for: .titan, hold: true, visibleFor: 5)
            viewing = true
            showInfo = false
            return
        case "pickname":
            // Arrived picker framing of Saturn with the soft name held visible (bars on).
            viewing = false
            showInfo = false
            mode = .heliocentric
            options.orbits = false
            options.trails = false
            let st = Ephemeris.state(jd: viewer.clock.jd)
            let d = ViewerState.arrivalDistance(.saturn, viewSize: viewer.viewSize)
            let pose = ScenicFraming.pickerArrivalPose(id: .saturn, state: st, distanceKm: d)
            seedOrbit(from: pose, focus: .saturn)
            setRate(1)
            showArrivalName(for: .saturn, hold: true)
            return
        case "galaxy":
            showGalaxy = true
        case "opening":
            applyOpeningView()
            return
        case "immersive":
            immersiveShot = true
            applyOpeningView()
            return
        case "orbittap", "orbittapback":
            // Solar orbits on; after 1.5 s tap a point on an orbit line (not on the body):
            // Neptune's orbit from the overview, or Saturn's own orbit after zooming away
            // from Saturn. The screenshot (~11 s) shows the arrival.
            viewing = false
            showInfo = false
            setOrbitDisplay(.solar)
            mode = .heliocentric
            viewer.mode = .heliocentric
            let back = name == "orbittapback"
            let target: BodyID = back ? .saturn : .neptune
            viewer.focus = back ? .saturn : .sun; focus = viewer.focus
            viewer.distanceKm = back ? 6.0e8 : 7.0e9
            viewer.yaw = 0.45
            viewer.pitch = back ? 0.5 : 0.72
            setRate(1)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let p = screenPointOnLine(target) { handleTap(at: p) }
            }
            return
        case "tap":
            // Inner solar system; after 3 s simulate a tap 18 pt away from Mars (no marker on screen).
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 5.5e8; viewer.yaw = 0.4; viewer.pitch = 0.9
            mode = .heliocentric
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                if let m = viewer.markers.first(where: { $0.id == .mars }) {
                    handleTap(at: CGPoint(x: m.point.x + 18, y: m.point.y - 10))
                }
            }
        case "fast":
            // Max speed (10 years/s) in the opening view, with SceneKit's fps counter on screen.
            applyOpeningView()
            setRate(SpeedSteps.values.last!)
            debugStats = true
            return
        case "fasthelio":
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 7.0e9; viewer.yaw = 0.4; viewer.pitch = 0.9
            mode = .heliocentric
            setRate(SpeedSteps.values.last!)
            debugStats = true
        case "viewing":
            applyOpeningView()
            return
        case "controls":
            // Opening view after the first tap: controls visible.
            applyOpeningView()
            viewing = false
            return
        case "settings":
            // Japanese labels so the timing controls (build 44) are readable in CI shots.
            applyOpeningView()
            viewing = false
            SleepTimer.shared.durationMinutes = 120
            AppLanguage.shared.code = "ja"
            showSettings = true
            return
        case "ufo", "ufoearth", "ufosaturn":
            // Screenshot-only: pin the clock 8 s into a :00 window so the saucer is fully
            // faded in, and park it on the camera-facing side of Earth or Saturn.
            // Normal launches never pass "-shot", so users are unaffected.
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = .current
            var c = cal.dateComponents([.year, .month, .day, .hour], from: Date())
            c.minute = 0
            c.second = 8
            UFOEvent.nowOverride = cal.date(from: c)
            let body: BodyID = name == "ufosaturn" ? .saturn : .earth
            UFOEvent.screenshotBesideCamera = body
            viewing = true
            showInfo = false
            mode = .heliocentric
            options.orbits = false
            options.trails = false
            let st = Ephemeris.state(jd: viewer.clock.jd)
            let d = ViewerState.arrivalDistance(body, viewSize: viewer.viewSize)
            let pose = ScenicFraming.pickerArrivalPose(id: body, state: st, distanceKm: d)
            seedOrbit(from: pose, focus: body)
            setRate(1)
            return
        case "tourhelix":
            // Legacy seed name: a settled tour stop (Jupiter), UI hidden. The live tour
            // no longer has a helix opening; it starts on a shuffled body.
            startTour(course: [.scenic(.jupiter)], flyToFirst: false)
            viewing = true
            showInfo = false
            return
        case "touropen":

            // A settled tour frame centred on a planet (Jupiter), UI hidden. The live tour
            // shuffles this among every other body-centred shot; the screenshot pins one.
            startTour(course: [.scenic(.jupiter)], flyToFirst: false)
            viewing = true
            return
        case "tour2":
            startTour(course: [.scenic(.earthMars)], flyToFirst: false)
            viewing = true
            return
        case "tourcomfort":
            // Build 39 comfort flight Mars -> Jupiter, held in the travel phase (eyes on Jupiter).
            viewing = true
            showInfo = false
            touring = true
            optionsBeforeTour = options
            orbitDisplayBeforeTour = orbitDisplay
            options.orbits = false
            options.trails = false
            options.belt = true
            options.comets = true
            tour.startHeldFly(from: .stop(.body(.mars)), to: .stop(.body(.jupiter)), progress: 0.93)
            return
        case "beltover":
            // Overview from above the Sun (~10 AU out): the 1.0.0 belt look.
            viewing = true
            showInfo = false
            setOrbitDisplay(.solar)
            mode = .heliocentric
            viewer.mode = .heliocentric
            options.orbits = false
            options.belt = true
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 1.6e9
            viewer.yaw = 0.45
            viewer.pitch = 1.2
            setRate(1)
            return
        case "tourdepart":
            // Just after leaving Jupiter for Saturn (build 41 near-plane fix): Jupiter is still
            // close behind the camera's gaze and must stay solid.
            viewing = true
            showInfo = false
            touring = true
            optionsBeforeTour = options
            orbitDisplayBeforeTour = orbitDisplay
            options.orbits = false
            options.trails = false
            options.belt = true
            options.comets = true
            tour.startHeldFly(from: .stop(.body(.jupiter)), to: .stop(.body(.neptune)), progress: 0.07)
            return
        case "tourdepart2":
            // Just after leaving Jupiter for Saturn (build 41 near-plane fix): Jupiter is still
            // close behind the camera's gaze and must stay solid.
            viewing = true
            showInfo = false
            touring = true
            optionsBeforeTour = options
            orbitDisplayBeforeTour = orbitDisplay
            options.orbits = false
            options.trails = false
            options.belt = true
            options.comets = true
            tour.startHeldFly(from: .stop(.body(.jupiter)), to: .stop(.body(.neptune)), progress: 0.04)
            return
        case "tourfly":
            viewing = true
            showInfo = false
            touring = true
            optionsBeforeTour = options
            orbitDisplayBeforeTour = orbitDisplay
            options.orbits = false
            options.trails = false
            options.belt = true
            options.comets = true
            tour.startHeldFly(from: .scenic(.jupiter), to: .scenic(.earthMars), progress: 0.45)
            return
        case "tour0", "tourjupiter", "toursaturn", "tourbelt":
            // Named body stops (belt/sun are no longer in the live course; screenshots still
            // request them by starting a one-leg course when the body is allowed).
            let target: [String: TourStop] = ["tour0": .body(.sun), "tourjupiter": .body(.jupiter),
                                              "toursaturn": .body(.saturn), "tourbelt": .belt]
            startTour(course: [.stop(target[name]!)], flyToFirst: false)
            return
        case "topbar":
            // Full chrome, including the sleep button immediately trailing of the settings gear.
            applyLaunchComposition(.jupiter)
            viewing = false
            showInfo = false
            setRate(1)
            return
        case "barlive":
            applyLaunchComposition(.jupiter)
            viewing = false
            setRate(86_400)   // not LIVE, so the red LIVE button reads as an action
            return
        case "launchname":
            // 2nd+ launch composition, chrome hidden, featured body name held top-leading.
            applyLaunchComposition(.jupiter)
            showArrivalName(for: .jupiter, hold: true, visibleFor: 5)
            viewing = true
            showInfo = false
            return
        case "launch1": applyLaunchComposition(.saturnSunBand); return
        case "launch2": applyLaunchComposition(.saturnMoonClose); return
        case "launch3": applyLaunchComposition(.uranus); return
        case "launch4": applyLaunchComposition(.jupiter); return
        case "launch5": applyLaunchComposition(.earthMars); return
        case "launch6": applyLaunchComposition(.saturnTiltedMoon); return
        case "launch7": applyLaunchComposition(.saturnBelowRings); return
        case "launch8": applyLaunchComposition(.pluto); return
        case "launch9": applyLaunchComposition(.sunComet); return
        case "launch10": applyLaunchComposition(.titan); return
        case "launch11": applyLaunchComposition(.greyMoon); return
        case "comet", "cometgal":
            // Comet Encke at its next perihelion (searched day by day), paused, tail in view.
            var best = viewer.clock.jd, bestR = Double.infinity
            for d in stride(from: 0.0, through: 1_300, by: 1) {
                let jd = viewer.clock.jd + d
                let r = length(Ephemeris.position(.encke, jd: jd))
                if r < bestR { bestR = r; best = jd }
            }
            viewer.clock.set(jd: best)
            setRate(0)
            mode = name == "cometgal" ? .galactic : .heliocentric
            options.orbits = false
            viewer.focus = name == "cometgal" ? .sun : .encke; focus = viewer.focus
            viewer.distanceKm = name == "cometgal" ? 4.0e8 : 9.0e7
            viewer.yaw = 1.2; viewer.pitch = 0.35
            viewing = true
            showInfo = false
            return
        case "infoslow", "infofast":
            // Info card for Earth at real time vs 10 years/s: the speeds must read the same.
            viewer.focus = .earth; focus = .earth
            mode = .heliocentric
            setRate(name == "infofast" ? 315_576_000 : 1)
            viewing = false
            showInfo = true
            return
        case "beltg", "belth":
            applyOpeningView()
            if name == "belth" { mode = .heliocentric }
            options.orbits = false
            viewer.distanceKm = 1.25e9; viewer.pitch = 0.6
            setRate(3_600)
            return
        case "settingshelio":
            applyOpeningView()
            viewing = false
            mode = .heliocentric
            showSettings = true
            return
        case "music":
            applyOpeningView()
            viewing = false
            let m = AmbientMusic.shared
            if let t = m.tracks.dropFirst(1).first, m.isIncluded(t) { m.toggleIncluded(t) }
            if let t = m.tracks.dropFirst(3).first { m.play(t) }
            showSettings = true
            showMusic = true
            return
        case "languagehe":
            applyOpeningView()
            viewing = false
            AppLanguage.shared.code = "he"
            showSettings = true
            return
        case "sleep":
            startSleepMode(showMessage: false)
            return
        case "sleepmsg":
            startSleepMode(showMessage: true, holdMessage: true)
            return
        case "picksaturn":
            // Arrived picker framing of Saturn: globe ~1/3 of the width, rings ~75–80%,
            // plenty of black space. Bars visible, time at 1× LIVE.
            viewing = false
            showInfo = false
            mode = .heliocentric
            options.orbits = false
            options.trails = false
            let st = Ephemeris.state(jd: viewer.clock.jd)
            let d = ViewerState.arrivalDistance(.saturn, viewSize: viewer.viewSize)
            let pose = ScenicFraming.pickerArrivalPose(id: .saturn, state: st, distanceKm: d)
            seedOrbit(from: pose, focus: .saturn)
            setRate(1)
            return
        case "pickfly":
            // Mid final-approach of a picker flight (Sun overview → Jupiter), held in the ease-out.
            viewing = false
            showInfo = false
            mode = .heliocentric
            options.orbits = false
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 5.5e8
            viewer.yaw = 0.4
            viewer.pitch = 0.9
            viewer.beginApproach(to: .jupiter, hold: 0.78)
            focus = .jupiter
            return
        case "picker":
            viewing = false
            showPicker = true
            return
        case "fly":
            // Same call the body list makes: fly from the Sun to Jupiter after 2 s.
            viewer.focus = .sun; focus = .sun
            viewer.distanceKm = 5.5e8; viewer.yaw = 0.4; viewer.pitch = 0.9
            mode = .heliocentric
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                select(.jupiter)
            }
        default: break
        }
        viewer.mode = mode
    }
}

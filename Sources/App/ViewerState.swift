import simd
import Foundation
import QuartzCore
import AstroCore

enum FrameMode: Int { case heliocentric, galactic }

struct DisplayOptions: Equatable {
    var labels = true
    var orbits = true
    var trails = true
    var moons = true
    var dwarfs = true
    var comets = true
    var belt = true
}

/// A camera flight to a body (picker, orbit tap): the shared `ComfortFlight` plan (same as the
/// tour), held mid-flight only for screenshots.
struct ApproachFly {
    var plan: ComfortFlight.Plan
    var toId: BodyID
    var start: CFTimeInterval
    var hold: Double?

    func pose(now: CFTimeInterval) -> CameraPose {
        if let hold { return plan.pose(progress: hold) }
        return plan.pose(at: now - start)
    }
    func finished(now: CFTimeInterval) -> Bool { hold == nil && now - start >= plan.duration }
}

/// One tappable line (an orbit or a helix trail): node origin in scene units plus its local
/// Float vertices, exactly as drawn this frame.
struct TapLine {
    var origin: SIMD3<Float>
    var points: [SIMD3<Float>]
    var closed: Bool
}

struct ScreenMarker {
    var id: BodyID
    var point: CGPoint   // UIKit coordinates (origin top-left)
    var radius: CGFloat  // on-screen radius of the body's disc (points)
}

/// State shared between the main thread (gestures, UI) and SceneKit's render thread.
final class ViewerState: @unchecked Sendable {
    private let lock = NSLock()
    let clock = SimClock()

    private var _yaw = 0.6, _pitch = 0.35, _distanceKm = 60_000.0
    private var _focus: BodyID = .earth
    private var _sleepFraming = false
    private var _customPose: CameraPose?
    private var _tourPlayer: ((CFTimeInterval, EphemerisState) -> CameraPose)?
    private var _scenicShot: ScenicShot?
    private var _scenicDrift = 0.0
    private var _scenicCenterOnBody = false
    private var _approachFly: ApproachFly?
    private var _pendingArrival: BodyID?
    /// Body-relative lock used after a picker flight so the last interpolated pose
    /// continues without a snap onto the yaw/pitch orbit camera.
    private var _followId: BodyID?
    private var _followDir = V3(1, 0, 0)
    private var _followDistance = 0.0
    private var _followUp = V3(0, 0, 1)
    private var _mode: FrameMode = .heliocentric
    private var _options = DisplayOptions()
    private var _markers: [ScreenMarker] = []
    private var _labels: [LabelItem] = []
    private var _viewSize = CGSize(width: 390, height: 844)
    /// During a tour: cap the frame rate and skip work the user cannot see.
    private var _tourPerformance = false
    /// Visible orbit / trail lines as drawn this frame, for tap picking.
    private var _tapLines: [BodyID: TapLine] = [:]

    func read<T>(_ f: (ViewerState) -> T) -> T { f(self) }

    var yaw: Double { get { locked { _yaw } } set { locked { _yaw = newValue } } }
    var pitch: Double {
        get { locked { _pitch } }
        set { locked { _pitch = min(max(newValue, -1.52), 1.52) } }
    }
    var distanceKm: Double { get { locked { _distanceKm } } set { locked { _distanceKm = newValue } } }
    var focus: BodyID { get { locked { _focus } } set { locked { _focus = newValue } } }
    /// Sleep mode: renderer places the camera near Saturn looking inward, every frame.
    var sleepFraming: Bool { get { locked { _sleepFraming } } set { locked { _sleepFraming = newValue } } }
    /// Tour (and similar): an explicit ecliptic camera pose, updated by the director.
    var customPose: CameraPose? {
        get { locked { _customPose } }
        // Clearing the locked pose also stops a tour pose player (tour ended or handed off).
        set { locked { _customPose = newValue; if newValue == nil { _tourPlayer = nil } } }
    }
    /// Tour: pose as a function of render time, evaluated by the renderer every frame so the
    /// motion is even (not stepped by the 30 Hz director timer). `customPose` keeps the
    /// director's latest sample for hand-offs.
    var tourPlayer: ((CFTimeInterval, EphemerisState) -> CameraPose)? {
        get { locked { _tourPlayer } }
        set { locked { _tourPlayer = newValue } }
    }
    /// Launch composition: the renderer recomputes the pose each frame from the ephemeris.
    var scenicShot: ScenicShot? { get { locked { _scenicShot } } set { locked { _scenicShot = newValue } } }
    /// 0...1 progress through a scenic shot's slow drift (used with scenicShot).
    var scenicDrift: Double { get { locked { _scenicDrift } } set { locked { _scenicDrift = min(max(newValue, 0), 1) } } }
    /// When true, the renderer snaps the scenic look-at to the focused planet/moon.
    var scenicCenterOnBody: Bool { get { locked { _scenicCenterOnBody } } set { locked { _scenicCenterOnBody = newValue } } }
    var approachFly: ApproachFly? { get { locked { _approachFly } } set { locked { _approachFly = newValue } } }
    var mode: FrameMode { get { locked { _mode } } set { locked { _mode = newValue } } }
    var options: DisplayOptions { get { locked { _options } } set { locked { _options = newValue } } }
    var markers: [ScreenMarker] { get { locked { _markers } } set { locked { _markers = newValue } } }
    var labels: [LabelItem] { get { locked { _labels } } set { locked { _labels = newValue } } }
    var viewSize: CGSize { get { locked { _viewSize } } set { locked { _viewSize = newValue } } }
    var tourPerformance: Bool { get { locked { _tourPerformance } } set { locked { _tourPerformance = newValue } } }
    var tapLines: [BodyID: TapLine] { get { locked { _tapLines } } set { locked { _tapLines = newValue } } }

    /// Picker-arrival distance: the globe fills ~33% of the screen width (Saturn's rings
    /// then span ~75–80%), with plenty of black space around. Uses the visual equatorial radius.
    static func arrivalDistance(_ id: BodyID, viewSize: CGSize) -> Double {
        let b = Catalog.body(id)
        let r = b.radiusKm * max(b.shape.x, b.shape.y, b.shape.z, 1)
        let aspect = max(viewSize.width, 1) / max(viewSize.height, 1)
        let d = ScenicFraming.distanceForWidthFill(radiusKm: r, fill: ScenicFraming.pickerArrivalFill, aspect: aspect)
        return b.kind == .comet ? max(d, 600) : d
    }

    static func minDistance(_ id: BodyID) -> Double {
        let b = Catalog.body(id)
        return b.radiusKm * max(b.shape.x, b.shape.y, b.shape.z) * 1.15
    }
    static let maxDistanceKm = 3.0e11

    /// Fly from the current camera to a well-framed arrival at `id` with the shared flight
    /// (`ComfortFlight`: turn in place, then a straight line to the predicted arrival pose,
    /// slow-fast-slow).
    /// Planets arrive on their sunlit side; moons keep the parent in the background.
    /// `hold` keeps the flight at that progress (0...1) for screenshots.
    func beginApproach(to id: BodyID, hold: Double? = nil) {
        locked {
            // Only a no-op while the camera is still locked on this body's arrival framing.
            // After the user pans or zooms away, selecting the same body flies back to it.
            if hold == nil, _approachFly == nil, _followId == id, _focus == id { return }
            if hold == nil, let fly = _approachFly, fly.toId == id { return }
            let now = CACurrentMediaTime()
            let st = Ephemeris.state(jd: clock.jd)
            let fromPose = currentPoseLocked(state: st, now: now)
            let d1 = Self.arrivalDistance(id, viewSize: _viewSize)
            let plan = ComfortFlight.plan(from: fromPose, jd: clock.jd, daysPerSecond: clock.rate / 86_400,
                                          arrival: { jd in
                ScenicFraming.pickerArrivalPose(id: id, state: Ephemeris.state(jd: jd), distanceKm: d1)
            }, turnScale: FlightTiming.turnScale, travelScale: FlightTiming.travelScale)
            _followId = nil
            _approachFly = ApproachFly(plan: plan, toId: id, start: now, hold: hold)
            _focus = id
            _customPose = nil
            _tourPlayer = nil
            _scenicShot = nil
            _scenicDrift = 0
            _scenicCenterOnBody = false
            _sleepFraming = false
        }
    }

    /// Pose of a flight in progress, or nil if none.
    func approachPose(now: CFTimeInterval) -> CameraPose? {
        locked { _approachFly?.pose(now: now) }
    }

    func approachFinished(now: CFTimeInterval) -> Bool {
        locked { _approachFly?.finished(now: now) ?? false }
    }


    func finishApproach(_ pose: CameraPose, at st: EphemerisState) {
        locked {
            let id = _approachFly?.toId ?? _focus
            let body = st[id]
            var dir = pose.position - body
            if length(dir) < 1 { dir = V3(1, 0, 0) * Self.arrivalDistance(id, viewSize: _viewSize) }
            _followId = id
            _followDir = normalize(dir)
            _followDistance = length(dir)
            _followUp = length(pose.up) > 1e-8 ? pose.up : V3(0, 0, 1)
            seedOrbitLocked(from: pose, focus: id, state: st)
            _approachFly = nil
            _customPose = nil
            _tourPlayer = nil
            _scenicShot = nil
            _pendingArrival = id
        }
    }

    /// Body-relative pose after a picker arrival; nil if the user has taken over the orbit camera.
    func followPose() -> CameraPose? {
        locked {
            guard let id = _followId, _followDistance > 0 else { return nil }
            let body = Ephemeris.position(id, jd: clock.jd)
            return CameraPose(position: body + _followDir * _followDistance, lookAt: body, up: _followUp)
        }
    }

    func clearFollowLock() {
        locked { _followId = nil }
    }

    func takePendingArrival() -> BodyID? {
        locked {
            let id = _pendingArrival
            _pendingArrival = nil
            return id
        }
    }

    /// Cancel a mid-flight approach and return the pose to seed the orbit camera.
    func cancelApproach(now: CFTimeInterval = CACurrentMediaTime()) -> (CameraPose, BodyID)? {
        locked {
            guard let fly = _approachFly else { return nil }
            _approachFly = nil
            return (fly.pose(now: now), fly.toId)
        }
    }

    /// The pose on screen right now, from the same sources the renderer uses, so a new flight
    /// always departs from exactly where the camera is (no jump).
    private func currentPoseLocked(state st: EphemerisState, now: CFTimeInterval) -> CameraPose {
        if let fly = _approachFly { return fly.pose(now: now) }
        if let id = _followId, _followDistance > 0 {
            let body = st[id]
            return CameraPose(position: body + _followDir * _followDistance, lookAt: body, up: _followUp)
        }
        if let player = _tourPlayer { return player(now, st) }
        if let p = _customPose { return p }
        if _sleepFraming {
            let p = SleepFraming.pose(sun: st[.sun], saturn: st[.saturn])
            return CameraPose(position: p.position, lookAt: p.lookAt, up: V3(0, 0, 1))
        }
        if let shot = _scenicShot {
            return _scenicCenterOnBody
                ? ScenicFraming.tourPose(shot, state: st, drift: _scenicDrift)
                : ScenicFraming.pose(shot, state: st, drift: _scenicDrift)
        }
        let focus = st[_focus]
        let dirScene = V3(cos(_pitch) * sin(_yaw), sin(_pitch), cos(_pitch) * cos(_yaw))
        let dirEcl = V3(dirScene.x, -dirScene.z, dirScene.y)
        return CameraPose(position: focus + dirEcl * _distanceKm, lookAt: focus, up: V3(0, 0, 1))
    }

    fileprivate func seedOrbitLocked(from pose: CameraPose, focus: BodyID, state st: EphemerisState) {
        let rel = Frames.eclToScene * (pose.position - st[focus])
        let d = length(rel)
        _focus = focus
        _distanceKm = max(d, Self.minDistance(focus))
        if d > 1e-6 {
            _pitch = asin(max(-1, min(1, rel.y / d)))
            _yaw = atan2(rel.x, rel.z)
        }
    }

    private func locked<T>(_ f: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return f()
    }
}

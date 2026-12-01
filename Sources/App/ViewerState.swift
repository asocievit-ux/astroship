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

struct FlyTransition {
    var from: BodyID
    var to: BodyID
    var start: CFTimeInterval
    var duration: CFTimeInterval
    var d0: Double
    var d1: Double
}

/// Body-picker flight: a TourFlight.approach from the current pose to a well-framed
/// arrival, held mid-flight only for screenshots.
struct ApproachFly {
    var from: CameraPose
    var toId: BodyID
    /// Unit ecliptic direction from the body to the camera at arrival.
    var arrivalDir: V3
    var arrivalDistance: Double
    var arrivalUp: V3
    var start: CFTimeInterval
    var duration: CFTimeInterval
    var hold: Double?
    /// When set, the arrival is the live UFO-spot pose (re-anchored each frame).
    var ufoSpot: UFOSpot? = nil
    /// End pose locked to the body's position at `jd` (stable framing as the body moves).
    func endPose(body: V3) -> CameraPose {
        CameraPose(position: body + arrivalDir * arrivalDistance, lookAt: body, up: arrivalUp)
    }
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
    private var _scenicShot: ScenicShot?
    private var _scenicDrift = 0.0
    private var _scenicCenterOnBody = false
    private var _fly: FlyTransition?
    private var _approachFly: ApproachFly?
    private var _pendingArrival: BodyID?
    /// Body-relative lock used after a picker flight so the last interpolated pose
    /// continues without a snap onto the yaw/pitch orbit camera.
    private var _followId: BodyID?
    private var _followDir = V3(1, 0, 0)
    private var _followDistance = 0.0
    private var _followUp = V3(0, 0, 1)
    /// Tour camera evaluated each render frame from the same ephemeris as the bodies.
    private var _tourKind: TourStopKind?
    private var _tourStopStart: CFTimeInterval = 0
    private var _tourFlyFrom: CameraPose?
    private var _tourFlyStart: CFTimeInterval = 0
    private var _tourFlyDuration: Double = 0
    private var _tourFlyHold: Double?
    private var _lastTourPose: CameraPose?
    private var _mode: FrameMode = .heliocentric
    private var _ufoMode = false
    private var _ufoSpot: UFOSpot?
    private var _options = DisplayOptions()
    private var _markers: [ScreenMarker] = []
    private var _labels: [LabelItem] = []
    private var _viewSize = CGSize(width: 390, height: 844)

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
    /// Prefer `tourPose(state:now:)` during a tour so the camera is body-relative.
    var customPose: CameraPose? { get { locked { _customPose } } set { locked { _customPose = newValue } } }
    var lastTourPose: CameraPose? { locked { _lastTourPose } }
    var hasTourCamera: Bool { locked { _tourKind != nil } }
    var tourFlying: Bool { locked { _tourKind != nil && _tourFlyFrom != nil } }

    func beginTourSettled(_ kind: TourStopKind, at now: CFTimeInterval) {
        locked {
            _tourKind = kind
            _tourStopStart = now
            _tourFlyFrom = nil
            _tourFlyHold = nil
            _focus = kind.focus
            _customPose = nil
            _scenicShot = nil
            _scenicCenterOnBody = false
            _approachFly = nil
            _followId = nil
            _ufoSpot = nil
            _fly = nil
            _sleepFraming = false
        }
    }

    func beginTourFly(from: CameraPose, to kind: TourStopKind, start: CFTimeInterval,
                      duration: Double, hold: Double? = nil) {
        locked {
            _tourKind = kind
            _tourFlyFrom = from
            _tourFlyStart = start
            _tourFlyDuration = max(duration, 1e-6)
            _tourFlyHold = hold
            _focus = kind.focus
            _customPose = nil
            _scenicShot = nil
            _scenicCenterOnBody = false
            _approachFly = nil
            _followId = nil
            _ufoSpot = nil
            _fly = nil
            _sleepFraming = false
        }
    }

    func clearTourCamera() {
        locked {
            _tourKind = nil
            _tourFlyFrom = nil
            _tourFlyHold = nil
            _lastTourPose = nil
        }
    }

    /// Body-relative tour camera for this frame's ephemeris (`st` must be the same
    /// state used to place the bodies). Flights re-anchor the destination to the
    /// live body; settled motion is computed here so the camera follows a tiny or
    /// fast moon without jitter.
    func tourPose(state st: EphemerisState, now: CFTimeInterval) -> CameraPose? {
        locked { tourPoseLocked(state: st, now: now) }
    }

    fileprivate func tourPoseLocked(state st: EphemerisState, now: CFTimeInterval) -> CameraPose? {
        guard let kind = _tourKind else { return nil }
        let pose: CameraPose
        if let from = _tourFlyFrom {
            let u = _tourFlyHold ?? min(1, (now - _tourFlyStart) / _tourFlyDuration)
            pose = TourCamera.flyPose(from: from, to: kind, state: st, t: u)
        } else {
            pose = TourCamera.settledPose(kind, state: st, elapsed: max(0, now - _tourStopStart))
        }
        _lastTourPose = pose
        return pose
    }
    /// Launch composition: the renderer recomputes the pose each frame from the ephemeris.
    var scenicShot: ScenicShot? { get { locked { _scenicShot } } set { locked { _scenicShot = newValue } } }
    /// 0...1 progress through a scenic shot's slow drift (used with scenicShot).
    var scenicDrift: Double { get { locked { _scenicDrift } } set { locked { _scenicDrift = min(max(newValue, 0), 1) } } }
    /// When true, the renderer snaps the scenic look-at to the focused planet/moon.
    var scenicCenterOnBody: Bool { get { locked { _scenicCenterOnBody } } set { locked { _scenicCenterOnBody = newValue } } }
    var fly: FlyTransition? { get { locked { _fly } } set { locked { _fly = newValue } } }
    var approachFly: ApproachFly? { get { locked { _approachFly } } set { locked { _approachFly = newValue } } }
    var mode: FrameMode { get { locked { _mode } } set { locked { _mode = newValue } } }
    var ufoMode: Bool { get { locked { _ufoMode } } set { locked { _ufoMode = newValue } } }
    var ufoSpot: UFOSpot? { get { locked { _ufoSpot } } set { locked { _ufoSpot = newValue } } }
    var options: DisplayOptions { get { locked { _options } } set { locked { _options = newValue } } }
    var markers: [ScreenMarker] { get { locked { _markers } } set { locked { _markers = newValue } } }
    var labels: [LabelItem] { get { locked { _labels } } set { locked { _labels = newValue } } }
    var viewSize: CGSize { get { locked { _viewSize } } set { locked { _viewSize = newValue } } }

    /// Nice viewing distance for a body (km from its centre).
    static func defaultDistance(_ id: BodyID) -> Double {
        let b = Catalog.body(id)
        switch b.kind {
        case .star: return b.radiusKm * 6
        case .planet: return id == .saturn ? b.radiusKm * 7 : b.radiusKm * 4.5
        case .comet: return 600
        default: return max(b.radiusKm * 5, 60)
        }
    }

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

    /// Tour: a slower fly with an explicit end distance.
    func flyTo(_ id: BodyID, duration: Double, distanceKm d1: Double) {
        locked {
            _fly = FlyTransition(from: _focus, to: id, start: CACurrentMediaTime(), duration: duration,
                                 d0: _distanceKm, d1: d1)
            _focus = id
        }
    }

    func flyTo(_ id: BodyID) {
        beginApproach(to: id)
    }

    /// Fly from the current camera to a well-framed, forward-facing arrival at `id`.
    /// The last stretch eases out so the globe grows gradually (no snap / pop-in).
    /// `hold` keeps the flight at that progress (0...1) for screenshots.
    func beginApproach(to id: BodyID, hold: Double? = nil) {
        locked {
            let st = Ephemeris.state(jd: clock.jd)
            let fromPose = currentPoseLocked(state: st)
            if hold == nil, _focus == id, _approachFly == nil, _fly == nil {
                // Already on this body — do not snap the distance.
                return
            }
            let d1 = Self.arrivalDistance(id, viewSize: _viewSize)
            // Arrival: planets from the sunlit side (~30° phase); moons keep the
            // parent in the background. The flight is a straight line to that pose.
            func arrival(at jd: Double) -> CameraPose {
                let st1 = Ephemeris.state(jd: jd)
                return ScenicFraming.pickerArrivalPose(id: id, state: st1, distanceKm: d1,
                                                       fromCamera: fromPose.position, fromUp: fromPose.up)
            }
            var toPose = arrival(at: clock.jd)
            var duration = TourFlight.duration(from: fromPose, to: toPose)
            let jd1 = clock.jd + duration * clock.rate / 86_400
            toPose = arrival(at: jd1)
            duration = TourFlight.duration(from: fromPose, to: toPose)
            let body1 = Ephemeris.position(id, jd: jd1)
            var dir = toPose.position - body1
            if length(dir) < 1 { dir = V3(1, 0, 0) }
            _followId = nil
            _ufoSpot = nil
            _approachFly = ApproachFly(from: fromPose, toId: id, arrivalDir: normalize(dir),
                                       arrivalDistance: length(dir) > 1 ? length(toPose.position - body1) : d1,
                                       arrivalUp: toPose.up,
                                       start: CACurrentMediaTime(), duration: duration, hold: hold)
            _focus = id
            _fly = nil
            _customPose = nil
            _scenicShot = nil
            _scenicDrift = 0
            _scenicCenterOnBody = false
            _sleepFraming = false
        }
    }


    /// Fly a straight ease-out approach to a UFO-mode anomaly, zoomed close enough to see it.
    func beginApproach(to spot: UFOSpot, hold: Double? = nil) {
        locked {
            let st = Ephemeris.state(jd: clock.jd)
            let fromPose = currentPoseLocked(state: st)
            _ufoSpot = spot
            let toPose = UFOSpots.pose(spot, now: CACurrentMediaTime(), state: st, pinned: true)
            let duration = TourFlight.duration(from: fromPose, to: toPose)
            let id = spot.focus
            var dir = toPose.position - toPose.lookAt
            if length(dir) < 1 { dir = toPose.position - st[id] }
            if length(dir) < 1 { dir = V3(1, 0, 0) }
            _followId = nil
            _approachFly = ApproachFly(from: fromPose, toId: id, arrivalDir: normalize(dir),
                                       arrivalDistance: max(length(dir), 1),
                                       arrivalUp: toPose.up,
                                       start: CACurrentMediaTime(), duration: duration, hold: hold,
                                       ufoSpot: spot)
            _focus = id
            _fly = nil
            _customPose = nil
            _scenicShot = nil
            _scenicDrift = 0
            _scenicCenterOnBody = false
            _sleepFraming = false
        }
    }

    /// Snap to a UFO spot (screenshots). The follow lock keeps the feature framed.
    func lockToUFOSpot(_ spot: UFOSpot) {
        locked {
            _ufoSpot = spot
            _focus = spot.focus
            _approachFly = nil
            _followId = spot.focus
            _fly = nil
            _customPose = nil
            _scenicShot = nil
            _scenicDrift = 0
            _scenicCenterOnBody = false
            _sleepFraming = false
            let st = Ephemeris.state(jd: clock.jd)
            let pose = UFOSpots.pose(spot, now: CACurrentMediaTime(), state: st, pinned: true)
            seedOrbitLocked(from: pose, focus: spot.focus, state: st)
            // Keep the follow lock (seedOrbitLocked does not clear it).
        }
    }

    /// Interpolated pose of a picker approach, or nil if none is in flight.
    /// The destination is re-anchored to the live body each frame so the globe stays locked
    /// and there is no jitter or jump when the flight ends.
    func approachPose(now: CFTimeInterval) -> CameraPose? {
        locked {
            guard let fly = _approachFly else { return nil }
            let u = fly.hold ?? min(1, (now - fly.start) / max(fly.duration, 1e-6))
            let to: CameraPose
            if let spot = fly.ufoSpot {
                to = UFOSpots.pose(spot, now: now, state: Ephemeris.state(jd: clock.jd), pinned: true)
            } else {
                let body = Ephemeris.position(fly.toId, jd: clock.jd)
                to = fly.endPose(body: body)
            }
            return TourFlight.approach(from: fly.from, to: to, t: u)
        }
    }

    var approachHold: Double? { locked { _approachFly?.hold } }

    func finishApproach(_ pose: CameraPose, at st: EphemerisState) {
        locked {
            let id = _approachFly?.toId ?? _focus
            let body = st[id]
            var dir = pose.position - body
            if length(dir) < 1, let fly = _approachFly { dir = fly.arrivalDir * fly.arrivalDistance }
            if length(dir) < 1 { dir = V3(1, 0, 0) }
            _followId = id
            _followDir = normalize(dir)
            _followDistance = length(dir)
            _followUp = length(pose.up) > 1e-8 ? pose.up : (_approachFly?.arrivalUp ?? V3(0, 0, 1))
            _ufoSpot = _approachFly?.ufoSpot
            seedOrbitLocked(from: pose, focus: id, state: st)
            _approachFly = nil
            _fly = nil
            _customPose = nil
            _scenicShot = nil
            _pendingArrival = id
        }
    }

    /// Body-relative pose after a picker arrival; nil if the user has taken over the orbit camera.
    func followPose() -> CameraPose? {
        locked {
            if let spot = _ufoSpot, _followId != nil {
                return UFOSpots.pose(spot, now: CACurrentMediaTime(), state: Ephemeris.state(jd: clock.jd), pinned: true)
            }
            guard let id = _followId, _followDistance > 0 else { return nil }
            let body = Ephemeris.position(id, jd: clock.jd)
            return CameraPose(position: body + _followDir * _followDistance, lookAt: body, up: _followUp)
        }
    }

    func clearFollowLock() {
        locked { _followId = nil; _ufoSpot = nil }
    }

    func takePendingArrival() -> BodyID? {
        locked {
            let id = _pendingArrival
            _pendingArrival = nil
            return id
        }
    }

    /// Cancel a mid-flight picker approach and return the pose to seed the orbit camera.
    func cancelApproach(now: CFTimeInterval = CACurrentMediaTime()) -> (CameraPose, BodyID)? {
        locked {
            guard let fly = _approachFly else { return nil }
            let u = fly.hold ?? min(1, (now - fly.start) / max(fly.duration, 1e-6))
            let id = fly.toId
            let to: CameraPose
            if let spot = fly.ufoSpot {
                to = UFOSpots.pose(spot, now: now, state: Ephemeris.state(jd: clock.jd), pinned: true)
            } else {
                let body = Ephemeris.position(id, jd: clock.jd)
                to = fly.endPose(body: body)
            }
            let pose = TourFlight.approach(from: fly.from, to: to, t: u)
            _approachFly = nil
            _ufoSpot = nil
            return (pose, id)
        }
    }

    private func currentPoseLocked(state st: EphemerisState) -> CameraPose {
        if let fly = _approachFly {
            let now = CACurrentMediaTime()
            let u = fly.hold ?? min(1, (now - fly.start) / max(fly.duration, 1e-6))
            let to: CameraPose
            if let spot = fly.ufoSpot {
                to = UFOSpots.pose(spot, now: now, state: Ephemeris.state(jd: clock.jd), pinned: true)
            } else {
                let body = Ephemeris.position(fly.toId, jd: clock.jd)
                to = fly.endPose(body: body)
            }
            return TourFlight.approach(from: fly.from, to: to, t: u)
        }
        if let p = tourPoseLocked(state: st, now: CACurrentMediaTime()) { return p }
        if let p = _customPose { return p }
        if let shot = _scenicShot {
            return _scenicCenterOnBody
                ? ScenicFraming.tourPose(shot, state: st, drift: _scenicDrift)
                : ScenicFraming.pose(shot, state: st, drift: _scenicDrift)
        }
        if _sleepFraming {
            let p = SleepFraming.pose(sun: st[.sun], saturn: st[.saturn])
            return CameraPose(position: p.position, lookAt: p.lookAt, up: V3(0, 0, 1))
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
        let floor = _ufoSpot != nil
            ? Catalog.body(focus).radiusKm * max(Catalog.body(focus).shape.x, Catalog.body(focus).shape.y,
                                                   Catalog.body(focus).shape.z, 1) * 1.015
            : Self.minDistance(focus)
        _distanceKm = max(d, floor)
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

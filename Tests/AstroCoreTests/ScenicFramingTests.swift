import XCTest
import Foundation
import simd
@testable import AstroCore

final class ScenicFramingTests: XCTestCase {
    let jd = 2_461_364.5  // 2026-11-20

    func testLaunchShotsHaveEleven() {
        XCTAssertEqual(ScenicFraming.launchShots.count, 11)
        XCTAssertEqual(ScenicFraming.launchShots.map(\.rawValue), [
            "saturnSunBand", "saturnMoonClose", "uranus", "jupiter", "earthMars",
            "saturnTiltedMoon", "saturnBelowRings", "pluto", "sunComet", "titan", "greyMoon"
        ])
    }

    func testPosesLookAtTheirBody() {
        let st = Ephemeris.state(jd: jd)
        for shot in ScenicShot.allCases {
            let pose = ScenicFraming.pose(shot, state: st)
            let id = ScenicFraming.focus(of: shot)
            let focus = st[id]
            let toFocus = focus - pose.position
            let dist = length(toFocus)
            XCTAssertGreaterThan(dist, 1, "\(shot) camera coincides with focus")
            XCTAssertFalse(pose.position.x.isNaN)
            // Tight Saturn+moon close-ups look just past the moon so the globe crops
            // in the background; the look-at point itself is not near Saturn's centre.
            // Require that at least part of the focused body's disc lies within a
            // generous cone around the look direction (half the diagonal FOV).
            let forward = normalize(pose.lookAt - pose.position)
            let cosAng = dot(forward, toFocus / dist)
            XCTAssertGreaterThan(cosAng, 0, "\(shot) focus is behind the camera")
            let ang = acos(min(1, max(-1, cosAng)))
            let bodyAng = atan(Catalog.body(id).radiusKm / dist)
            let fovX = 2 * atan(tan(ScenicFraming.fovY / 2) * ScenicFraming.portraitAspect)
            let halfDiag = sqrt(ScenicFraming.fovY * ScenicFraming.fovY + fovX * fovX) / 2
            XCTAssertLessThan(ang - bodyAng, halfDiag,
                              "\(shot) focus disc misses the frame (ang=\(ang), body=\(bodyAng))")
        }
    }

    func testJupiterFillsMostOfTheWidth() {
        let st = Ephemeris.state(jd: jd)
        let pose = ScenicFraming.pose(.jupiter, state: st)
        let d = length(pose.position - st[.jupiter])
        let r = Catalog.body(.jupiter).radiusKm
        let fovX = 2 * atan(tan(ScenicFraming.fovY / 2) * ScenicFraming.portraitAspect)
        let fill = 2 * atan(r / d) / fovX
        XCTAssertGreaterThan(fill, 0.6)
        XCTAssertLessThan(fill, 0.95)
    }

    func testFlightEaseOutSlowsNearTheEnd() {
        // Last 20% of time covers less distance than the previous 20%.
        let d0 = 2e8, d1 = 20_000.0
        let mid = TourFlight.mixDistance(from: d0, to: d1, u: 0.6)
        let late = TourFlight.mixDistance(from: d0, to: d1, u: 0.8)
        let end = TourFlight.mixDistance(from: d0, to: d1, u: 1)
        XCTAssertGreaterThan(mid - late, late - end)
        XCTAssertEqual(end, d1, accuracy: 1)
        XCTAssertLessThan(TourFlight.mixDistance(from: d0, to: d1, u: 0.2), d0)
    }

    func testFlightEaseInSlowsAtTheStart() {
        // First 20% of time covers less distance than the next 20% (slow departure).
        let d0 = 2e8, d1 = 20_000.0
        let a = TourFlight.mixDistance(from: d0, to: d1, u: 0)
        let b = TourFlight.mixDistance(from: d0, to: d1, u: 0.2)
        let c = TourFlight.mixDistance(from: d0, to: d1, u: 0.4)
        XCTAssertLessThan(a - b, b - c)
        XCTAssertEqual(a, d0, accuracy: 1)
    }

    func testTourShotsCentreOnABody() {
        let st = Ephemeris.state(jd: jd)
        XCTAssertFalse(ScenicFraming.tourShots.contains(.sunStreak))
        XCTAssertFalse(ScenicFraming.tourShots.contains(.sunComet))
        XCTAssertFalse(ScenicFraming.tourShots.isEmpty)
        for shot in ScenicFraming.tourShots {
            let id = ScenicFraming.focus(of: shot)
            switch Catalog.body(id).kind {
            case .planet, .moon, .dwarf: break
            default: XCTFail("\(shot) focuses \(id), which is not a planet, moon or dwarf")
            }
            let pose = ScenicFraming.tourPose(shot, state: st)
            let miss = length(pose.lookAt - st[id])
            XCTAssertLessThan(miss, 1, "\(shot) tour look-at is not on the focused body")
        }
    }

    func testPickerArrivalFillsAboutAThirdOfTheWidth() {
        let aspect = 960.0 / 2079.0
        let r = 60_268.0  // Saturn's visual equatorial radius
        let d = ScenicFraming.distanceForWidthFill(radiusKm: r, fill: ScenicFraming.pickerArrivalFill, aspect: aspect)
        let fovX = 2 * atan(tan(ScenicFraming.fovY / 2) * aspect)
        let frac = 2 * atan(r / d) / fovX
        XCTAssertEqual(frac, 0.30, accuracy: 0.01)
        // Rings (~2.27× the equatorial radius) should span about two-thirds of the width.
        let ringFrac = 2 * atan((r * 2.27) / d) / fovX
        XCTAssertEqual(ringFrac, 0.68, accuracy: 0.04)
        // Farther than the old close-up (7× radius) so the globe is not huge.
        XCTAssertGreaterThan(d / r, 12)
    }

    func testApproachStaysOnAStraightLine() {
        let from = CameraPose(position: V3(1e8, 4e7, 0), lookAt: V3(0, 1e7, 0), up: V3(0, 0, 1))
        let target = V3(0, 0, 0)
        let dir = normalize(from.position - target)
        let to = CameraPose(position: target + dir * 20_000, lookAt: target, up: V3(0, 0, 1))
        let mid = TourFlight.approach(from: from, to: to, t: 0.45)
        let span = to.position - from.position
        let off = mid.position - from.position
        let cross = length(cross(span, off)) / length(span)
        XCTAssertLessThan(cross, 1, "picker approach must stay on the straight line")
        let d60 = length(TourFlight.approach(from: from, to: to, t: 0.60).position - to.position)
        let d90 = length(TourFlight.approach(from: from, to: to, t: 0.90).position - to.position)
        let d100 = length(TourFlight.approach(from: from, to: to, t: 1).position - to.position)
        XCTAssertGreaterThan(d60 - d90, d90 - d100, "final approach should decelerate")
        XCTAssertEqual(d100, 0, accuracy: 1)
    }

    func testApproachLooksAtTheTargetEarly() {
        let from = CameraPose(position: V3(1e8, 0, 0), lookAt: V3(0, 0, 0), up: V3(0, 0, 1))
        let to = CameraPose(position: V3(20_000, 0, 0), lookAt: V3(0, 0, 0), up: V3(0, 0, 1))
        let mid = TourFlight.approach(from: from, to: to, t: 0.20)
        let ahead = normalize(mid.lookAt - mid.position)
        let toTarget = normalize(V3(0, 0, 0) - mid.position)
        XCTAssertGreaterThan(dot(ahead, toTarget), 0.98, "approach should already look at the target")
        let d60 = length(TourFlight.approach(from: from, to: to, t: 0.60).position - to.lookAt)
        let d90 = length(TourFlight.approach(from: from, to: to, t: 0.90).position - to.lookAt)
        let d100 = length(TourFlight.approach(from: from, to: to, t: 1).position - to.lookAt)
        XCTAssertGreaterThan(d60 - d90, d90 - d100, "final approach should decelerate")
        XCTAssertEqual(d100, 20_000, accuracy: 1)
    }

    func testTourStopsAreSunlit() {
        let dates: [Double] = [AstroTime.j2000, 2_461_000, 2_464_000]
        for jd in dates {
            let st = Ephemeris.state(jd: jd)
            for id in Catalog.tourBodyIDs where Catalog.body(id).kind != .moon {
                let d = max(Catalog.body(id).radiusKm * 8, 1_000)
                let pose = ScenicFraming.tourStopPose(id: id, state: st, distanceKm: d)
                let dir = normalize(pose.position - st[id])
                let toSun = normalize(st[.sun] - st[id])
                let phase = acos(min(1, max(-1, dot(dir, toSun)))) * 180 / .pi
                XCTAssertGreaterThan(dot(dir, toSun), 0, "\(id) at jd=\(jd) is on the night side")
                XCTAssertGreaterThan(phase, 15, "\(id) at jd=\(jd) is too face-on (\(phase)°)")
                XCTAssertLessThan(phase, 45, "\(id) at jd=\(jd) phase \(phase)° is outside 20–40°")
                XCTAssertEqual(length(pose.position - st[id]), d, accuracy: 1)
                XCTAssertGreaterThan(dot(normalize(pose.lookAt - pose.position), normalize(st[id] - pose.position)), 0.99)
            }
        }
    }

    func testTourPlanetOrbitStaysOnTheLitSide() {
        let st = Ephemeris.state(jd: 2_461_000)
        let id = BodyID.earth
        let d = Catalog.body(id).radiusKm * 8
        let base = ScenicFraming.tourStopPose(id: id, state: st, distanceKm: d)
        let axis = ScenicFraming.tourStopOrbitAxis(id: id, state: st)
        let toSun = normalize(st[.sun] - st[id])
        XCTAssertGreaterThan(dot(normalize(axis), toSun), 0.99, "planet orbit axis should be the Sun–body line")
        let r0 = base.position - st[id]
        let phase0 = acos(min(1, max(-1, dot(normalize(r0), toSun))))
        for deg in [0.0, 20.0, 44.0] {
            let a = deg * .pi / 180
            let c = cos(a), s = sin(a)
            let r = r0 * c + cross(axis, r0) * s + axis * dot(axis, r0) * (1 - c)
            let phase = acos(min(1, max(-1, dot(normalize(r), toSun))))
            XCTAssertEqual(phase, phase0, accuracy: 0.02, "phase should stay constant while orbiting the Sun line")
            XCTAssertGreaterThan(dot(normalize(r), toSun), 0)
        }
    }

    func testTourMoonShowsParentInTheBackground() {
        let dates: [Double] = [AstroTime.j2000, 2_461_000, 2_464_000]
        let halfFov = ScenicFraming.fovY / 2
        for jd in dates {
            let st = Ephemeris.state(jd: jd)
            for id in Catalog.tourBodyIDs where Catalog.body(id).kind == .moon {
                guard let parent = Catalog.body(id).parent else { continue }
                let d = max(Catalog.body(id).radiusKm * 8, 200)
                let pose = ScenicFraming.tourStopPose(id: id, state: st, distanceKm: d)
                let moon = st[id], par = st[parent]
                let look = normalize(pose.lookAt - pose.position)
                XCTAssertGreaterThan(dot(look, normalize(moon - pose.position)), 0.995, "\(id) not centred")
                let toParent = par - pose.position
                let parentAng = acos(min(1, max(-1, dot(look, normalize(toParent)))))
                XCTAssertLessThan(parentAng, halfFov + 2 * .pi / 180,
                                  "\(id) at jd=\(jd): parent is \(parentAng * 180 / .pi)° off-centre, outside the FOV")
                XCTAssertGreaterThan(length(par - pose.position), length(moon - pose.position) * 0.98,
                                     "\(id): parent should be behind the moon")
                let dir = normalize(pose.position - moon)
                let toSun = normalize(st[.sun] - moon)
                let far = normalize(moon - par)
                if dot(far, toSun) > 0.1 {
                    XCTAssertGreaterThan(dot(dir, toSun), 0, "\(id) at jd=\(jd) should be dayside when the far side is lit")
                } else {
                    // Hard geometry: lean toward the Sun rather than sitting on the dark far axis.
                    XCTAssertGreaterThan(dot(dir, toSun), dot(far, toSun) - 1e-6,
                                         "\(id) at jd=\(jd) should lean toward the Sun")
                }
            }
        }
    }


    func testPickerApproachLocksOntoAMovingBody() {
        let from = CameraPose(position: V3(1e8, 0, 0), lookAt: V3(5e7, 0, 0), up: V3(0, 0, 1))
        let body0 = V3(0, 0, 0)
        let body1 = V3(0, 8_000, 0)
        let dir = normalize(from.position - body0)
        let d = 20_000.0
        func pose(body: V3, t: Double) -> CameraPose {
            let to = CameraPose(position: body + dir * d, lookAt: body, up: V3(0, 0, 1))
            return TourFlight.approach(from: from, to: to, t: t)
        }
        let end = pose(body: body1, t: 1)
        XCTAssertEqual(length(end.lookAt - body1), 0, accuracy: 1)
        XCTAssertEqual(length(end.position - body1), d, accuracy: 1)
        let mid = pose(body: body1, t: 0.4)
        let ahead = normalize(mid.lookAt - mid.position)
        let toBody = normalize(body1 - mid.position)
        XCTAssertGreaterThan(dot(ahead, toBody), 0.98, "approach should stay locked on the moving body")
    }


    func testApproachIsContinuousThroughTheLastFrame() {
        let from = CameraPose(position: V3(1e8, 4e7, 0), lookAt: V3(0, 1e7, 0), up: V3(0, 0, 1))
        let target = V3(0, 0, 0)
        let dir = normalize(from.position - target)
        let to = CameraPose(position: target + dir * 20_000, lookAt: target, up: V3(0, 0, 1))
        let n = 120
        var prev = TourFlight.approach(from: from, to: to, t: 0)
        var maxStep = 0.0
        for i in 1...n {
            let u = Double(i) / Double(n)
            let pose = TourFlight.approach(from: from, to: to, t: u)
            let step = length(pose.position - prev.position)
            maxStep = max(maxStep, step)
            // No teleport: each 1/120 of the flight should move much less than the full span.
            XCTAssertLessThan(step, length(to.position - from.position) * 0.08,
                              "jump of \(step) km at t=\(u)")
            prev = pose
        }
        let end = TourFlight.approach(from: from, to: to, t: 1)
        XCTAssertEqual(length(end.position - to.position), 0, accuracy: 1e-6)
        XCTAssertGreaterThan(maxStep, 0)
    }

    func testPickerMoonArrivalShowsTheParent() {
        let st = Ephemeris.state(jd: 2_461_000)
        let cam = st[.sun] + V3(0, 0, 5e8)
        let halfFov = ScenicFraming.fovY / 2
        for id in Catalog.tourBodyIDs where Catalog.body(id).kind == .moon {
            guard let parent = Catalog.body(id).parent else { continue }
            let d = max(Catalog.body(id).radiusKm * 8, 200)
            let pose = ScenicFraming.pickerArrivalPose(id: id, state: st, distanceKm: d,
                                                       fromCamera: cam, fromUp: V3(0, 0, 1))
            let tour = ScenicFraming.tourStopPose(id: id, state: st, distanceKm: d)
            XCTAssertEqual(length(pose.position - tour.position), 0, accuracy: 1)
            let look = normalize(pose.lookAt - pose.position)
            let moon = st[id], par = st[parent]
            XCTAssertGreaterThan(dot(look, normalize(moon - pose.position)), 0.995)
            let parentAng = acos(min(1, max(-1, dot(look, normalize(par - pose.position)))))
            XCTAssertLessThan(parentAng, halfFov + 2 * .pi / 180, "\(id) parent not in frame")
        }
    }

    func testLaunchMoonShotsShowTheParent() {
        let st = Ephemeris.state(jd: 2_461_000)
        let halfFov = ScenicFraming.fovY / 2
        for shot in [ScenicShot.titan, .greyMoon] {
            let pose = ScenicFraming.pose(shot, state: st)
            let moon = ScenicFraming.focus(of: shot)
            let parent = Catalog.body(moon).parent!
            let look = normalize(pose.lookAt - pose.position)
            XCTAssertGreaterThan(dot(look, normalize(st[moon] - pose.position)), 0.995)
            let parentAng = acos(min(1, max(-1, dot(look, normalize(st[parent] - pose.position)))))
            XCTAssertLessThan(parentAng, halfFov + 2 * .pi / 180, "\(shot) parent not in frame")
        }
    }


    func testPickerPlanetArrivalIsSunlit() {
        let st = Ephemeris.state(jd: 2_461_000)
        let cam = st[.sun] + V3(0, 0, 5e8)
        for id in Catalog.tourBodyIDs where Catalog.body(id).kind != .moon {
            let d = max(Catalog.body(id).radiusKm * 8, 1_000)
            let pose = ScenicFraming.pickerArrivalPose(id: id, state: st, distanceKm: d,
                                                       fromCamera: cam, fromUp: V3(0, 0, 1))
            let tour = ScenicFraming.tourStopPose(id: id, state: st, distanceKm: d)
            XCTAssertEqual(length(pose.position - tour.position), 0, accuracy: 1, "\(id) picker should match tour sunlit pose")
            let dir = normalize(pose.position - st[id])
            let toSun = normalize(st[.sun] - st[id])
            let phase = acos(min(1, max(-1, dot(dir, toSun)))) * 180 / .pi
            XCTAssertGreaterThan(dot(dir, toSun), 0, "\(id) is on the night side")
            XCTAssertGreaterThan(phase, 15, "\(id) is too face-on (\(phase)°)")
            XCTAssertLessThan(phase, 45, "\(id) phase \(phase)° is outside ~30°")
        }
    }

    func testTourSettledCameraTracksFastMoons() {
        // Same-state, body-relative offset must stay smooth at 60 fps, 1×, even for
        // tiny moons that orbit close and fast (Phobos, Deimos, and peers).
        let ids: [BodyID] = [.phobos, .deimos, .mimas, .miranda, .moon]
        let fps = 60.0
        let seconds = 3.0
        for id in ids {
            let d = max(Catalog.body(id).radiusKm * 5, 60) * 1.7
            let kind = TourStopKind.body(id, distanceKm: d)
            var jd = 2_461_000.0
            var prevOff: V3?
            var prevDelta = V3()
            for i in 0...Int(fps * seconds) {
                let st = Ephemeris.state(jd: jd)
                let pose = TourCamera.settledPose(kind, state: st, elapsed: Double(i) / fps)
                let body = st[id]
                let lookErr = length(pose.lookAt - body)
                XCTAssertLessThan(lookErr, 1e-3, "\(id) lookAt drifted \(lookErr) km at frame \(i)")
                let off = pose.position - body
                if let prev = prevOff {
                    let delta = off - prev
                    if i > 1 {
                        // Second difference of the body-relative offset: intended orbit
                        // is ~2°/s, so this is millimetres-to-metres per frame², not km.
                        let accel = length(delta - prevDelta)
                        XCTAssertLessThan(accel, 0.05,
                                          "\(id) camera-to-body offset jerked \(accel) km at frame \(i)")
                    }
                    prevDelta = delta
                }
                prevOff = off
                jd += 1.0 / (fps * 86_400)
            }
        }
    }

    func testTourSettledMotionIsMonotonic() {
        let st = Ephemeris.state(jd: 2_461_000)
        let halfFov = ScenicFraming.fovY / 2
        for id in Catalog.tourBodyIDs {
            let d = max(Catalog.body(id).radiusKm * 5, 60) * 1.7
            let kind = TourStopKind.body(id, distanceKm: d)
            let base = TourCamera.arrivalPose(kind, state: st)
            let axis = ScenicFraming.tourStopOrbitAxis(id: id, state: st)
            let r0 = base.position - st[id]
            var radial = r0 - axis * dot(axis, r0)
            if length(radial) < 1e-6 { continue }
            radial = normalize(radial)
            let tangent = normalize(cross(axis, radial))
            var prevDist: Double?
            var prevAngle = -1.0
            for step in 0...220 {
                let t = Double(step) * 0.1
                let pose = TourCamera.settledPose(kind, state: st, elapsed: t)
                let r = pose.position - st[id]
                let dist = length(r)
                if let p = prevDist {
                    XCTAssertLessThanOrEqual(dist, p + 1e-6, "\(id) dolly reversed at t=\(t)")
                }
                prevDist = dist
                let ang = atan2(dot(r, tangent), dot(r, radial))
                if prevAngle > -0.5 {
                    var dAng = ang - prevAngle
                    if dAng < -.pi { dAng += 2 * .pi }
                    XCTAssertGreaterThan(dAng, -1e-9, "\(id) orbit reversed at t=\(t) (dθ=\(dAng))")
                    XCTAssertGreaterThan(dAng, 0, "\(id) orbit stalled at t=\(t)")
                }
                prevAngle = ang
                XCTAssertGreaterThan(dot(normalize(pose.lookAt - pose.position), normalize(st[id] - pose.position)), 0.995,
                                     "\(id) not centred at t=\(t)")
                if Catalog.body(id).kind == .moon, let parent = Catalog.body(id).parent {
                    let parentAng = acos(min(1, max(-1, dot(normalize(pose.lookAt - pose.position),
                                                           normalize(st[parent] - pose.position)))))
                    XCTAssertLessThan(parentAng, halfFov + 2 * .pi / 180,
                                      "\(id) lost parent at t=\(t) (\(parentAng * 180 / .pi)°)")
                }
                if Catalog.body(id).kind != .moon {
                    let toSun = normalize(st[.sun] - st[id])
                    XCTAssertGreaterThan(dot(normalize(r), toSun), 0, "\(id) left the dayside at t=\(t)")
                }
            }
        }
    }

    func testTourFlightIsContinuousAcrossTheTransition() {
        // Whole transition at 60 fps, 1×: last half-second of a Phobos stop, fly to
        // Deimos, first half-second of the Deimos stop. No frame-to-frame teleport.
        let fps = 60.0
        let dt = 1 / fps
        let pho = TourStopKind.body(.phobos, distanceKm: max(Catalog.body(.phobos).radiusKm * 5, 60) * 1.7)
        let dei = TourStopKind.body(.deimos, distanceKm: max(Catalog.body(.deimos).radiusKm * 5, 60) * 1.7)
        var jd = 2_461_000.0
        var elapsed = 21.5
        var current = TourCamera.settledPose(pho, state: Ephemeris.state(jd: jd), elapsed: elapsed)
        var prev = current
        enum Phase { case stopping, flying, arrived }
        var phase = Phase.stopping
        var flyFrom = current
        var flyDur = 1.0
        var flyU = 0.0
        var destElapsed = 0.0
        var steps: [Double] = []
        var startStep: Double = 0
        var arrivalStep: Double = 0
        // 0.5 s left on Phobos + up to 9 s fly + 0.5 s on Deimos
        for _ in 1...Int((0.5 + 10 + 0.5) * fps) {
            if phase == .arrived && destElapsed >= 0.5 { break }
            jd += dt / 86_400
            let st = Ephemeris.state(jd: jd)
            if phase == .stopping && elapsed + dt >= 22 {
                phase = .flying
                flyFrom = current
                let dest = TourCamera.settledPose(dei, state: st, elapsed: 0)
                flyDur = TourFlight.duration(from: flyFrom, to: dest)
                flyU = 0
                // t = 0 is identically the current pose.
                let start = TourCamera.flyPose(from: flyFrom, to: dei, state: st, t: 0)
                XCTAssertEqual(length(start.position - flyFrom.position), 0, accuracy: 1e-9)
                XCTAssertEqual(length(start.lookAt - flyFrom.lookAt), 0, accuracy: 1e-9)
            }
            let p: CameraPose
            switch phase {
            case .stopping:
                elapsed += dt
                p = TourCamera.settledPose(pho, state: st, elapsed: elapsed)
            case .flying:
                flyU += dt / flyDur
                if flyU >= 1 {
                    p = TourCamera.settledPose(dei, state: st, elapsed: 0)
                    let end = TourCamera.flyPose(from: flyFrom, to: dei, state: st, t: 1)
                    XCTAssertEqual(length(end.position - p.position), 0, accuracy: 1e-6)
                    XCTAssertEqual(length(end.lookAt - p.lookAt), 0, accuracy: 1e-6)
                    phase = .arrived
                    destElapsed = 0
                } else {
                    p = TourCamera.flyPose(from: flyFrom, to: dei, state: st, t: flyU)
                }
            case .arrived:
                destElapsed += dt
                p = TourCamera.settledPose(dei, state: st, elapsed: destElapsed)
            }
            let step = length(p.position - prev.position)
            steps.append(step)
            if phase == .flying && flyU <= dt / flyDur + 1e-12 { startStep = step }
            if phase == .arrived && destElapsed == 0 { arrivalStep = step }
            current = p
            prev = p
        }
        XCTAssertGreaterThan(steps.count, 60)
        let gap = length(Ephemeris.position(.phobos, jd: 2_461_000) - Ephemeris.position(.deimos, jd: 2_461_000))
        let maxStep = steps.max() ?? 0
        XCTAssertLessThan(maxStep, gap * 0.15, "teleport of \(maxStep) km (gap \(gap))")
        // First fly frame continues from the stop; it must not jump tens of km
        // (a snapped yaw/pitch or stale arrival pose would).
        XCTAssertLessThan(startStep, 50, "jump of \(startStep) km at flight start")
        // Arrival frame is the last cinematic step, not a snap onto a stale pose.
        XCTAssertLessThan(arrivalStep, max(maxStep, 1) * 1.01)
        for i in 2..<(steps.count - 2) {
            let a = steps[i]
            let neigh = max(steps[i - 1], steps[i + 1], 1.0)
            if a > 1_000 {
                XCTAssertLessThan(a, neigh * 25, "frame \(i) jumped \(a) km vs neighbour \(neigh)")
            }
        }
    }

    func testTourPathEasesInAndOutOverTwoSeconds() {
        let from = CameraPose(position: V3(0, 0, 0), lookAt: V3(0, 0, 1), up: V3(0, 0, 1))
        let to = CameraPose(position: V3(1_000_000, 0, 0), lookAt: V3(1_000_000, 0, 1), up: V3(0, 0, 1))
        let T = TourFlight.duration(from: from, to: to)
        XCTAssertGreaterThanOrEqual(T, 4)
        // First 2 seconds (ease-in) cover less path than the following 2 seconds of cruise.
        let s0 = TourFlight.pathU(0, duration: T)
        let s2 = TourFlight.pathU(2 / T, duration: T)
        let s4 = TourFlight.pathU(4 / T, duration: T)
        XCTAssertEqual(s0, 0, accuracy: 1e-9)
        XCTAssertEqual(TourFlight.pathU(1, duration: T), 1, accuracy: 1e-9)
        XCTAssertLessThan(s2 - s0, s4 - s2)
        // Mid-cruise is constant speed: equal Δt ⇒ equal Δs.
        let mid = 0.5
        let dt = 0.5 / T
        let a = TourFlight.pathU(mid - dt, duration: T)
        let b = TourFlight.pathU(mid, duration: T)
        let c = TourFlight.pathU(mid + dt, duration: T)
        XCTAssertEqual(b - a, c - b, accuracy: 1e-6)
        // Last 2 seconds cover less than the 2 seconds of cruise before them.
        let sEnd = TourFlight.pathU(1, duration: T)
        let sTm2 = TourFlight.pathU((T - 2) / T, duration: T)
        let sTm4 = TourFlight.pathU((T - 4) / T, duration: T)
        XCTAssertLessThan(sEnd - sTm2, sTm2 - sTm4)
        // Position is a straight line; endpoints exact.
        let midPose = TourFlight.interpolate(from: from, to: to, t: 0.5, duration: T)
        XCTAssertEqual(midPose.position.y, 0, accuracy: 1e-6)
        XCTAssertEqual(length(TourFlight.interpolate(from: from, to: to, t: 0, duration: T).position - from.position), 0, accuracy: 1e-9)
        XCTAssertEqual(length(TourFlight.interpolate(from: from, to: to, t: 1, duration: T).position - to.position), 0, accuracy: 1e-9)
    }


}

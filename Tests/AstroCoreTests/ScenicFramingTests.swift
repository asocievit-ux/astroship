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

    func testApproachLookFollowsTheSamePathU() {
        let from = CameraPose(position: V3(1e8, 0, 0), lookAt: V3(4e7, 0, 0), up: V3(0, 0, 1))
        let to = CameraPose(position: V3(20_000, 0, 0), lookAt: V3(0, 0, 0), up: V3(0, 0, 1))
        let T = TourFlight.approachDuration(from: from, to: to)
        let mid = TourFlight.approach(from: from, to: to, t: 0.50, duration: T)
        let lookT = max(T - TourFlight.pickerEaseOutSeconds, TourFlight.easeInSeconds)
        let lookS = TourFlight.pathU(min(1, (0.50 * T) / lookT), duration: lookT,
                                     easeIn: TourFlight.easeInSeconds,
                                     easeOut: TourFlight.pickerEaseOutSeconds)
        let expected = TourFlight.mix(from.lookAt, to.lookAt, lookS)
        XCTAssertEqual(length(mid.lookAt - expected), 0, accuracy: 1)
        // Last part of the ease-out is already on the arrival look (parent-in-frame for moons).
        let tLate = (T - 0.25) / T
        let late = TourFlight.approach(from: from, to: to, t: tLate, duration: T)
        XCTAssertEqual(length(late.lookAt - to.lookAt), 0, accuracy: 1)
        let d60 = length(TourFlight.approach(from: from, to: to, t: 0.60, duration: T).position - to.lookAt)
        let d90 = length(TourFlight.approach(from: from, to: to, t: 0.90, duration: T).position - to.lookAt)
        let d100 = length(TourFlight.approach(from: from, to: to, t: 1, duration: T).position - to.lookAt)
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
        let body1 = V3(0, 8_000, 0)
        let dir = normalize(from.position - V3(0, 0, 0))
        let d = 20_000.0
        let to = CameraPose(position: body1 + dir * d, lookAt: body1, up: V3(0, 0, 1))
        let end = TourFlight.approach(from: from, to: to, t: 1)
        XCTAssertEqual(length(end.lookAt - body1), 0, accuracy: 1)
        XCTAssertEqual(length(end.position - body1), d, accuracy: 1)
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


    func testPickerPlanetArrivalIsHalfLit() {
        let st = Ephemeris.state(jd: 2_461_000)
        let cam = st[.sun] + V3(0, 0, 5e8)
        for id in Catalog.tourBodyIDs where Catalog.body(id).kind != .moon && Catalog.body(id).kind != .star {
            let d = max(Catalog.body(id).radiusKm * 8, 1_000)
            let pose = ScenicFraming.pickerArrivalPose(id: id, state: st, distanceKm: d,
                                                       fromCamera: cam, fromUp: V3(0, 0, 1))
            let dir = normalize(pose.position - st[id])
            let toSun = normalize(st[.sun] - st[id])
            let phase = acos(min(1, max(-1, dot(dir, toSun)))) * 180 / .pi
            XCTAssertEqual(phase, 90, accuracy: 8, "\(id) phase \(phase)° should be ~90° (half-lit)")
            let forward = normalize(pose.lookAt - pose.position)
            let right = cross(forward, normalize(pose.up))
            XCTAssertGreaterThan(dot(toSun, right), 0, "\(id) lit side should be on the right")
            // Terminator vertical: the Sun direction is horizontal in camera space.
            XCTAssertLessThan(abs(dot(toSun, normalize(pose.up))), 0.2, "\(id) terminator is not vertical")
        }
    }

}

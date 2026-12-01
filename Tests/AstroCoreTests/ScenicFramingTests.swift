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
        XCTAssertEqual(frac, 0.33, accuracy: 0.01)
        // Rings (~2.27× the equatorial radius) should span about 75% of the width.
        let ringFrac = 2 * atan((r * 2.27) / d) / fovX
        XCTAssertEqual(ringFrac, 0.75, accuracy: 0.04)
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
}


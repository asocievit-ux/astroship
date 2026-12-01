import XCTest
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
}

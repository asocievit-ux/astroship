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
            let focus = st[ScenicFraming.focus(of: shot)]
            // The look-at is near the focused body (or the Sun for sun-centred shots).
            let miss = length(pose.lookAt - focus)
            let dist = length(pose.position - focus)
            XCTAssertGreaterThan(dist, 1, "\(shot) camera coincides with focus")
            XCTAssertLessThan(miss / max(dist, 1), 0.6, "\(shot) look-at too far from focus (\(miss) km)")
            XCTAssertFalse(pose.position.x.isNaN)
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
}

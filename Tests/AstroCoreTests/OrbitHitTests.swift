
import XCTest
import simd
@testable import AstroCore

final class OrbitHitTests: XCTestCase {

    func testTapNearASegmentSelectsThatOrbit() {
        let earth: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(100, 0), SIMD2(100, 100), SIMD2(0, 100)]
        let mars: [SIMD2<Double>] = [SIMD2(200, 0), SIMD2(300, 0), SIMD2(300, 100), SIMD2(200, 100)]
        let lines: [BodyID: [SIMD2<Double>]] = [.earth: earth, .mars: mars]
        // 10 pt above Earth's bottom edge, well inside 28 pt slop.
        let id = OrbitHit.nearest(tap: SIMD2(50, 10), polylines: lines, closed: true)
        XCTAssertEqual(id, .earth)
    }

    func testTapOutsideSlopMisses() {
        let earth: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(100, 0)]
        let id = OrbitHit.nearest(tap: SIMD2(50, 40), polylines: [.earth: earth], slop: 28, closed: false)
        XCTAssertNil(id)
    }

    func testNearestOfTwoOrbitsWins() {
        let earth: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(200, 0)]
        let venus: [SIMD2<Double>] = [SIMD2(0, 20), SIMD2(200, 20)]
        let lines: [BodyID: [SIMD2<Double>]] = [.earth: earth, .venus: venus]
        // 8 pt from Venus, 12 pt from Earth — both inside slop; Venus is closer.
        let id = OrbitHit.nearest(tap: SIMD2(80, 12), polylines: lines, slop: 28, closed: false)
        XCTAssertEqual(id, .venus)
    }

    func testClosedPolylineHitsTheClosingEdge() {
        // Side 120 so the tap at mid-left is 5 pt from the closing edge but ~60 pt
        // from the open polyline's corners (outside 28 pt slop).
        let square: [SIMD2<Double>] = [SIMD2(0, 0), SIMD2(120, 0), SIMD2(120, 120), SIMD2(0, 120)]
        let hitOpen = OrbitHit.nearest(tap: SIMD2(-5, 60), polylines: [.mars: square], slop: 28, closed: false)
        XCTAssertNil(hitOpen)
        let hitClosed = OrbitHit.nearest(tap: SIMD2(-5, 60), polylines: [.mars: square], slop: 28, closed: true)
        XCTAssertEqual(hitClosed, .mars)
    }

    func testBrokenPieceDoesNotBridgeAGap() {
        // Two visible pieces with a large gap (as when vertices behind the camera are dropped).
        let pieces: [BodyID: [[SIMD2<Double>]]] = [
            .jupiter: [
                [SIMD2(0, 0), SIMD2(10, 0)],
                [SIMD2(200, 0), SIMD2(210, 0)]
            ]
        ]
        // Mid-gap, far from both pieces.
        XCTAssertNil(OrbitHit.nearest(tap: SIMD2(105, 0), pieces: pieces, slop: 28))
        XCTAssertEqual(OrbitHit.nearest(tap: SIMD2(4, 6), pieces: pieces, slop: 28), .jupiter)
    }

    func testPointToSegmentEndsAndInterior() {
        let a = SIMD2(0.0, 0.0), b = SIMD2(10.0, 0.0)
        XCTAssertEqual(OrbitHit.pointToSegment(SIMD2(5, 3), a, b), 3, accuracy: 1e-12)
        XCTAssertEqual(OrbitHit.pointToSegment(SIMD2(-4, 0), a, b), 4, accuracy: 1e-12)
        XCTAssertEqual(OrbitHit.pointToSegment(SIMD2(13, 0), a, b), 3, accuracy: 1e-12)
    }
}

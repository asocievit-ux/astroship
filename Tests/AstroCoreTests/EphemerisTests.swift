import XCTest
import simd
@testable import AstroCore

/// Reference vectors: JPL Horizons, 2026-11-20 00:00 TDB, ecliptic J2000, km.
final class EphemerisTests: XCTestCase {
    let jd = 2_461_364.5

    func angle(_ a: V3, _ b: V3) -> Double { deg(acos(max(-1, min(1, dot(a, b) / (length(a) * length(b)))))) }

    func check(_ id: BodyID, _ ref: V3, deg tol: Double, rel: Double, file: StaticString = #filePath, line: UInt = #line) {
        let p = Ephemeris.position(id, jd: jd)
        XCTAssertLessThan(angle(p, ref), tol, "\(id) direction", file: file, line: line)
        XCTAssertLessThan(abs(length(p) - length(ref)) / length(ref), rel, "\(id) distance", file: file, line: line)
    }

    func testPlanets() {
        check(.earth, V3(7.987092595069732e7, 1.244009820683518e8, -8.411944543525577e3), deg: 0.05, rel: 0.001)
        check(.mars, V3(-8.001868543354674e7, 2.276555468113629e8, 6.732868756880328e6), deg: 0.1, rel: 0.002)
        check(.jupiter, V3(-5.640469060033547e8, 5.619855983866776e8, 1.028532471226734e7), deg: 0.2, rel: 0.003)
        check(.neptune, V3(4.462295013868309e9, 2.300393745809387e8, -1.075699600069034e8), deg: 0.2, rel: 0.003)
    }

    func testSmallBodies() {
        check(.pluto, V3(3.006628259631199e9, -4.385726024572298e9, -4.002902682355077e8), deg: 1.0, rel: 0.01)
        check(.ceres, V3(-3.684639781073622e7, 3.922073240984526e8, 1.920360594276419e7), deg: 1.0, rel: 0.01)
        check(.halley, V3(-2.891466937373227e9, 4.110072262103614e9, -1.473138263074067e9), deg: 5.0, rel: 0.05)
    }

    func testMoon() {
        let m = LunarTheory.geocentric(jd: jd)
        let ref = V3(3.827709728652904e5, -2.416044295628577e4, 1.772907575853804e4)
        XCTAssertLessThan(angle(m, ref), 0.3)
        XCTAssertLessThan(abs(length(m) - length(ref)), 1500)
    }

    func testSatellitesAtFitEpoch() {
        let io = Ephemeris.relativeToParent(.io, jd: jd)
        XCTAssertLessThan(angle(io, V3(-4.231644016859349e5, 1.558261840395834e4, -5.510462449771112e3)), 1.0)
        let titan = Ephemeris.relativeToParent(.titan, jd: jd)
        XCTAssertLessThan(angle(titan, V3(2.896251590706939e5, 1.040713554710573e6, -5.654169999412115e5)), 1.0)
    }

    func testCatalogueOrder() {
        for (k, b) in Catalog.all.enumerated() { XCTAssertEqual(b.id.rawValue, k) }
        XCTAssertEqual(Catalog.all.count, BodyID.allCases.count)
    }

    func testGalacticMotion() {
        XCTAssertEqual(GalacticMotion.speed, 242.6, accuracy: 0.5)
        XCTAssertEqual(GalacticMotion.galacticYearYears / 1e6, 219, accuracy: 5)
        // Direction of galactic rotation (l = 90, b = 0) is in Cygnus, about RA 318, Dec +48.
        let dirEq = Frames.eqToGal.transposed * V3(0, 1, 0)
        let ra = deg(atan2(dirEq.y, dirEq.x)) + 360, dec = deg(asin(dirEq.z))
        XCTAssertEqual(ra.truncatingRemainder(dividingBy: 360), 318, accuracy: 1)
        XCTAssertEqual(dec, 48.3, accuracy: 1)
    }

    func testClock() {
        var now = 1_000_000.0
        let clock = SimClock(wall: { now })
        let start = clock.jd
        clock.rate = 86_400
        now += 2
        XCTAssertEqual(clock.jd - start, 2, accuracy: 1e-6)
        clock.rate = 0
        now += 5
        XCTAssertEqual(clock.jd - start, 2, accuracy: 1e-6)
    }

    func testOrientationIsRotation() {
        let st = Ephemeris.state(jd: jd)
        for b in Catalog.all {
            let m = Ephemeris.orientation(b.id, state: st)
            let i = m * m.transposed
            XCTAssertEqual(i.r0.x, 1, accuracy: 1e-9); XCTAssertEqual(i.r1.y, 1, accuracy: 1e-9); XCTAssertEqual(i.r0.y, 0, accuracy: 1e-9)
        }
    }

    /// The drawn orbit is sampled from the same parent-relative ephemeris as the body, and
    /// index 0 is the current position, so the body sits on the path at several dates.
    func testBodiesLieOnDrawnOrbits() {
        let dates: [Double] = [AstroTime.j2000, jd, 2_464_000.0]
        let ids: [BodyID] = [.mercury, .venus, .earth, .moon, .mars, .jupiter, .saturn,
                             .io, .titan, .pluto, .ceres, .halley]
        // One pixel at a tight body-centred zoom and at a Sun-centred overview (50° FOV, 2622 px tall).
        func pixelKm(_ distanceKm: Double) -> Double {
            2 * distanceKm * tan(25.0 * .pi / 180) / 2622
        }
        let closePx = pixelKm(26_000)       // ~9.3 km
        let widePx = pixelKm(1.25e9)        // ~446_000 km
        for date in dates {
            for id in ids {
                let rel = Ephemeris.relativeToParent(id, jd: date)
                let pts = Ephemeris.orbitPolyline(id, jd: date, count: 720)
                XCTAssertGreaterThan(pts.count, 16, "\(id) empty orbit at \(date)")
                let miss = length(pts[0] - rel)
                XCTAssertLessThan(miss, 1e-3, "\(id) at jd=\(date) is \(miss) km off its orbit vertex")
                XCTAssertLessThan(miss, closePx)
                XCTAssertLessThan(miss, widePx)
                // Parent-centred: a moon polyline is much smaller than a heliocentric orbit.
                if Catalog.body(id).kind == .moon {
                    let rads = pts.map { length($0) }
                    XCTAssertLessThan(rads.max() ?? 0, 2e7, "\(id) orbit is not parent-centred")
                }
            }
        }
    }

    func testTourVisitsEveryPlanetMoonAndDwarfOnce() {
        let ids = Catalog.tourBodyIDs
        XCTAssertEqual(ids.count, 35, "tour must visit every catalog planet, moon and dwarf once per cycle")
        XCTAssertEqual(Set(ids).count, 35, "tour bodies must be unique")
        let byKind = Dictionary(grouping: Catalog.all, by: { $0.kind })
        let expected = (byKind[.planet] ?? []) + (byKind[.moon] ?? []) + (byKind[.dwarf] ?? [])
        XCTAssertEqual(Set(ids), Set(expected.map(\.id)))
        XCTAssertFalse(ids.contains(.sun))
        XCTAssertFalse(ids.contains(.halley))
        XCTAssertEqual((byKind[.planet] ?? []).count, 8)
        XCTAssertEqual((byKind[.moon] ?? []).count, 21)
        XCTAssertEqual((byKind[.dwarf] ?? []).count, 6)
    }
    func testOrbitArcIsDenseWhenViewedClose() {
        // Near Saturn (camera ~8 radii out) a coarse 720-gon is visibly polygonal;
        // the refined arc's segments must be short compared with the viewing distance.
        let jd = 2_461_000.0
        let id = BodyID.saturn
        let dView = Catalog.body(id).radiusKm * 8
        let a = length(Ephemeris.relativeToParent(id, jd: jd))
        let halfVis = dView * tan(ScenicFraming.fovY / 2) * 1.6
        let windowKm = max(halfVis * 2.4, dView * 0.8)
        let frac = min(0.25, windowKm / (2 * .pi * a))
        let targetSeg = max(dView * 0.012, 1)
        let n = min(2048, max(257, Int((2 * windowKm) / targetSeg) + 1)) | 1
        let pts = Ephemeris.orbitArc(id, jd: jd, fromFraction: -frac, toFraction: frac, count: n)
        XCTAssertGreaterThan(pts.count, 100)
        var maxSeg = 0.0
        for i in 1..<pts.count {
            maxSeg = max(maxSeg, length(pts[i] - pts[i - 1]))
        }
        XCTAssertLessThan(maxSeg, dView * 0.04, "close-up segment \(maxSeg) km is too long at distance \(dView)")
        // The current body (fraction 0, midpoint of a symmetric odd-count arc) sits on the path.
        let mid = pts[pts.count / 2]
        let now = Ephemeris.relativeToParent(id, jd: jd)
        XCTAssertLessThan(length(mid - now), 1, "arc midpoint should be the body's current position")
    }

}

import XCTest
import simd
@testable import AstroCore

/// The drawn orbit: closed osculating ellipse in Double, evenly spaced vertices, vertex 0 on
/// the body, and Float32 vertices made relative to a floating origin near the camera.
final class OrbitPrecisionTests: XCTestCase {

    private let unitKm = 1000.0
    private let jd = 2_461_000.0

    private func toScene(_ km: V3) -> SIMD3<Float> {
        let s = Frames.eclToScene * km / unitKm
        return SIMD3(Float(s.x), Float(s.y), Float(s.z))
    }

    private func trueScene(_ km: V3) -> V3 { Frames.eclToScene * km / unitKm }

    private func errKm(_ floatScene: SIMD3<Float>, _ trueScene: V3) -> Double {
        let e = V3(Double(floatScene.x), Double(floatScene.y), Double(floatScene.z)) - trueScene
        return length(e) * unitKm
    }

    /// Floating origin: node origin in Double, local offsets (pt − origin) as small Floats.
    private func sampleFloatError(id: BodyID) -> (naive: Double, fixed: Double) {
        let pts = OrbitPath.polyline(id, jd: jd)
        let parent = Ephemeris.position(.sun, jd: jd)
        let focus = parent + pts[0]
        let origin = pts[0]
        var naiveMax = 0.0, fixedMax = 0.0
        for k in Array(1...2) + Array((pts.count - 2)..<pts.count) {
            let p = pts[k]
            let truth = trueScene(parent + p - focus)
            naiveMax = max(naiveMax, errKm(toScene(parent - focus) + toScene(p), truth))
            fixedMax = max(fixedMax, errKm(toScene(parent + origin - focus) + toScene(p - origin), truth))
        }
        return (naiveMax, fixedMax)
    }

    func testSaturnAndNeptuneCloseUpsStayPreciseWithTheFloatingOrigin() {
        for id in [BodyID.saturn, .neptune] {
            let e = sampleFloatError(id: id)
            XCTAssertGreaterThan(e.naive, 40, "\(id): expected Float32 cancellation without the origin")
            XCTAssertLessThan(e.fixed, 2, "\(id): origin-relative vertices should stay within 2 km, got \(e.fixed)")
        }
    }

    func testOrbitIsClosedAndStartsOnTheBody() {
        for date in [AstroTime.j2000, jd, 2_464_000.0] {
            for body in Catalog.all where body.kind != .star {
                let id = body.id
                let rel = Ephemeris.relativeToParent(id, jd: date)
                let pts = OrbitPath.polyline(id, jd: date)
                XCTAssertGreaterThanOrEqual(pts.count, 256)
                XCTAssertLessThan(length(pts[0] - rel), 1e-3, "\(id) vertex 0 is off the body")
                // Closed: the last chord is an ordinary step, not a gap.
                let steps = (0..<pts.count).map { length(pts[($0 + 1) % pts.count] - pts[$0]) }
                let wrap = steps[pts.count - 1]
                XCTAssertLessThan(wrap, (steps.max() ?? 0) * 1.0001, "\(id) wrap chord \(wrap) km")
                if body.kind == .moon {
                    XCTAssertLessThan(pts.map { length($0) }.max() ?? 0, 2e7, "\(id) not parent-centred")
                }
            }
        }
    }

    /// Body positions a little later still lie on the ellipse drawn now (planets: Kepler with
    /// slowly drifting elements; moons: circles; the Moon: osculating, close over hours).
    func testBodyStaysOnItsOrbitShortlyAfter() {
        for (id, dt, tolKm) in [(BodyID.saturn, 30.0, 1_000.0), (.neptune, 30.0, 500.0), (.earth, 1.0, 2_000.0),
                                (.titan, 1.0, 1.0), (.moon, 0.1, 20.0), (.halley, 30.0, 500.0)] {
            guard let el = OrbitPath.ellipse(id, jd: jd) else { return XCTFail() }
            let later = Ephemeris.relativeToParent(id, jd: jd + dt)
            func d(_ E: Double) -> Double { length(el.point(eccentricAnomaly: E) - later) }
            var bestE = el.anomaly, best = Double.infinity
            for k in 0..<20_000 {
                let E = el.anomaly + 2 * .pi * Double(k) / 20_000
                if d(E) < best { best = d(E); bestE = E }
            }
            // Refine between the neighbouring samples (golden-section search).
            var lo = bestE - 2 * .pi / 20_000, hi = bestE + 2 * .pi / 20_000
            for _ in 0..<80 {
                let m1 = lo + (hi - lo) * 0.382, m2 = lo + (hi - lo) * 0.618
                if d(m1) < d(m2) { hi = m2 } else { lo = m1 }
            }
            best = min(best, d((lo + hi) / 2))
            XCTAssertLessThan(best, tolKm, "\(id) drifted \(best) km off its drawn orbit in \(dt) d")
        }
    }

    /// Evenly spaced: near-circular orbits have near-equal chords; eccentric comets still
    /// bend by at most ~1.5° per vertex at perihelion (no angular corners from far away).
    func testVerticesAreEvenAndCometsStayRound() {
        for id in [BodyID.earth, .saturn, .neptune, .titan] {
            let pts = OrbitPath.polyline(id, jd: jd)
            let steps = (0..<pts.count).map { length(pts[($0 + 1) % pts.count] - pts[$0]) }
            XCTAssertLessThan((steps.max() ?? 0) / (steps.min() ?? 1), 1.25, "\(id) spacing uneven")
        }
        for id in [BodyID.halley, .haleBopp, .encke, .swiftTuttle, .churyumov] {
            let pts = OrbitPath.polyline(id, jd: jd)
            var maxTurn = 0.0
            for i in 0..<pts.count {
                let a = pts[i], b = pts[(i + 1) % pts.count], c = pts[(i + 2) % pts.count]
                let t = acos(min(1, max(-1, dot(normalize(b - a), normalize(c - b)))))
                maxTurn = max(maxTurn, t)
            }
            XCTAssertLessThan(maxTurn * 180 / .pi, 1.5, "\(id) bends \(maxTurn * 180 / .pi)° at one vertex")
        }
    }

    func testOsculatingEllipseOfACircularStateIsACircle() {
        let mu = 398_600.0
        let r = V3(7000, 0, 0)
        let v = V3(0, (mu / 7000).squareRoot(), 0)
        let el = OrbitPath.osculating(r: r, v: v, mu: mu)
        XCTAssertEqual(el.a, 7000, accuracy: 1e-6)
        XCTAssertEqual(el.e, 0, accuracy: 1e-9)
        XCTAssertEqual(length(el.point(eccentricAnomaly: el.anomaly) - r), 0, accuracy: 1e-6)
    }
}

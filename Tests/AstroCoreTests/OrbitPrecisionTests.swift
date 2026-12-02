import XCTest
import simd
@testable import AstroCore

/// Reproduces the Float32 world-space cancellation that made close-up orbit lines
/// jitter (Saturn) or show sharp corners (Neptune), and checks the camera-relative
/// origin fix.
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

    /// Naive: convert parent and local vectors separately, then add in Float32
    /// (the build-35 placement: node at sun, vertices at ~1.4e6 / ~4.5e6 units).
    private func naiveWorld(parentKm: V3, localKm: V3, focusKm: V3) -> SIMD3<Float> {
        toScene(parentKm - focusKm) + toScene(localKm)
    }

    /// Fix: convert the node origin and the local offset (pt − origin) in double,
    /// so near-camera vertices are small Floats.
    private func fixedWorld(parentKm: V3, originKm: V3, localKm: V3, focusKm: V3) -> SIMD3<Float> {
        toScene(parentKm + originKm - focusKm) + toScene(localKm - originKm)
    }

    private func closeCamera(on id: BodyID, outwardKm: Double, alongKm: Double) -> (focus: V3, cam: V3, parent: V3, pts: [V3]) {
        let period = Catalog.periodDays(id, jd: jd) ?? 365.25
        let p = Ephemeris.relativeToParent(id, jd: jd)
        let p2 = Ephemeris.relativeToParent(id, jd: jd + period * 0.001)
        var tangent = p2 - p
        if length(tangent) < 1 { tangent = V3(0, 1, 0) }
        tangent = normalize(tangent)
        let outward = normalize(p)
        let parent = Ephemeris.position(.sun, jd: jd) // planets: parent is the Sun = 0
        let focus = parent + p
        let cam = focus + outward * outwardKm - tangent * alongKm
        let pts = Ephemeris.orbitPolylineAdaptive(id, jd: jd, cameraParentKm: cam - parent,
                                                  minCount: 256, maxCount: 3200)
        return (focus, cam, parent, pts)
    }

    /// Sample parent-frame points near the planet (independent of tessellation) and
    /// compare naive world-space Float addition to the camera-origin fix.
    private func sampleFloatError(id: BodyID) -> (naive: Double, fixed: Double, count: Int) {
        let period = Catalog.periodDays(id, jd: jd) ?? 365.25
        let body = Ephemeris.relativeToParent(id, jd: jd)
        let parent = Ephemeris.position(.sun, jd: jd)
        let focus = parent + body
        let origin = body
        var naiveMax = 0.0, fixedMax = 0.0, n = 0
        // A few hundred thousand km along the orbit, where the user saw the jitter/kinks.
        for k in -24...24 {
            if k == 0 { continue }
            let p = Ephemeris.relativeToParent(id, jd: jd + period * Double(k) * 0.00002)
            n += 1
            let truth = trueScene(parent + p - focus)
            naiveMax = max(naiveMax, errKm(naiveWorld(parentKm: parent, localKm: p, focusKm: focus), truth))
            fixedMax = max(fixedMax, errKm(fixedWorld(parentKm: parent, originKm: origin, localKm: p, focusKm: focus), truth))
        }
        return (naiveMax, fixedMax, n)
    }

    func testSaturnCloseUpNaiveFloatJittersAndOriginFixIsSmooth() {
        let e = sampleFloatError(id: .saturn)
        XCTAssertGreaterThan(e.count, 8)
        // ULP at ~9.5 AU (1.4e6 scene units) is ~125 km; cancellation makes this visible
        // as a sawtooth that gets worse closer to the planet.
        XCTAssertGreaterThan(e.naive, 40, "expected large Float32 cancellation near Saturn, got \(e.naive) km")
        XCTAssertLessThan(e.fixed, 2, "origin-relative Float vertices should stay within 2 km, got \(e.fixed) km")
        XCTAssertLessThan(e.fixed * 20, e.naive)
    }

    func testNeptuneCloseUpNaiveFloatKinksAndOriginFixIsSmooth() {
        let e = sampleFloatError(id: .neptune)
        XCTAssertGreaterThan(e.count, 8)
        // ULP at ~30 AU (~4.5e6 scene units) is ~500 km — sharp corners on the polyline.
        XCTAssertGreaterThan(e.naive, 150, "expected large Float32 cancellation near Neptune, got \(e.naive) km")
        XCTAssertLessThan(e.fixed, 2, "origin-relative Float vertices should stay within 2 km, got \(e.fixed) km")
        XCTAssertLessThan(e.fixed * 20, e.naive)
    }

    func testAdaptiveTessellationStaysDenseNearSaturnAndNeptune() {
        for id in [BodyID.saturn, BodyID.neptune] {
            let s = closeCamera(on: id, outwardKm: 80_000, alongKm: 200_000)
            XCTAssertGreaterThan(s.pts.count, 16)
            XCTAssertLessThanOrEqual(s.pts.count, 3200)
            var maxAngle = 0.0
            let camParent = s.cam - s.parent
            let n = s.pts.count
            for i in 0..<n {
                let a = s.pts[i], b = s.pts[(i + 1) % n]
                let close = max(Ephemeris.closestApproach(a, b, camParent), 1)
                if close > 8e6 { continue }
                maxAngle = max(maxAngle, length(b - a) / close)
            }
            XCTAssertLessThan(maxAngle, 0.05, "\(id) near-camera chords too coarse (\(maxAngle) rad)")
        }
    }

    func testOsculatingOrbitIsClosedAtTheBody() {
        for id in [BodyID.saturn, .neptune, .earth, .moon] {
            let a = Ephemeris.orbitSample(id, jd: jd, fraction: 0)
            let b = Ephemeris.orbitSample(id, jd: jd, fraction: 1)
            let rel = Ephemeris.relativeToParent(id, jd: jd)
            XCTAssertLessThan(length(a - rel), 1e-3, "\(id) fraction 0 off the body")
            XCTAssertLessThan(length(b - rel), 1e-3, "\(id) fraction 1 must meet the body")
            let pts = Ephemeris.orbitPolyline(id, jd: jd, count: 256)
            XCTAssertLessThan(length(pts[0] - rel), 1e-3)
            let wrap = length(pts[pts.count - 1] - pts[0])
            let step = length(pts[1] - pts[0])
            XCTAssertLessThan(wrap, step * 3, "\(id) wrap chord \(wrap) km vs step \(step) km")
        }
    }
}

import XCTest
import simd
@testable import AstroCore

/// Build 39: real-scale asteroid belt (invisible from afar) and the anti-motion-sickness tour flight.
final class ComfortBeltTests: XCTestCase {
    let jd = 2461377.0   // 2026-12-02

    private func viewDir(_ p: CameraPose) -> V3 { normalize(p.lookAt - p.position) }

    /// Real tour legs between catalog bodies: turn rate capped, no fast turn while moving,
    /// no position jump, exact arrival on the destination pose.
    func testTourLegsAreGentle() {
        let ids = Catalog.tourBodyIDs
        let st = Ephemeris.state(jd: jd)
        var rng = SplitMix64(seed: 7)
        var legs = 0
        for _ in 0..<40 {
            let a = ids[Int(rng.next() % UInt64(ids.count))]
            let b = ids[Int(rng.next() % UInt64(ids.count))]
            if a == b { continue }
            let from = ScenicFraming.tourStopPose(id: a, state: st, distanceKm: ScenicFraming.tourStopDistance(a))
            let to = ScenicFraming.tourStopPose(id: b, state: st, distanceKm: ScenicFraming.tourStopDistance(b))
            let plan = ComfortFlight.makePlan(from: from, to: to, arrivalJd: jd)
            let fps = 60.0
            let n = Int((plan.duration * fps).rounded(.up))
            var prev = plan.pose(at: 0)
            XCTAssertEqual(length(prev.position - from.position), 0, accuracy: 1e-6)
            var peakSpeed = 0.0
            var speeds: [Double] = [], rates: [Double] = []
            for k in 1...n {
                let t = min(plan.duration, Double(k) / fps)
                let p = plan.pose(at: t)
                speeds.append(length(p.position - prev.position) * fps)
                rates.append(ComfortFlight.angle(viewDir(prev), viewDir(p)) * fps)
                peakSpeed = max(peakSpeed, speeds.last!)
                prev = p
            }
            let peakRate = rates.max() ?? 0
            XCTAssertLessThan(peakRate, ComfortFlight.maxTurnRate * 1.05, "\(a)->\(b) turn \(peakRate * 180 / .pi)°/s")
            for (s, r) in zip(speeds, rates) where s > 0.1 * peakSpeed {
                XCTAssertLessThan(r, ComfortFlight.maxTravelTurnRate * 1.1,
                                  "\(a)->\(b) turns \(r * 180 / .pi)°/s while moving")
            }
            XCTAssertEqual(length(prev.position - to.position), 0, accuracy: 1)
            XCTAssertLessThan(ComfortFlight.angle(viewDir(prev), viewDir(to)), 1e-6)
            // The in-place turn really is in place.
            if plan.turnSeconds > 0 {
                XCTAssertEqual(length(plan.pose(at: plan.turnSeconds * 0.7).position - from.position), 0, accuracy: 1e-6)
            }
            legs += 1
        }
        XCTAssertGreaterThan(legs, 20)
    }

    func testTurnEndMatchesTravelStart() {
        let from = CameraPose(position: V3(1e8, 0, 0), lookAt: V3(1e8, 1e6, 0), up: V3(0, 0, 1))
        let to = CameraPose(position: V3(-2e8, 5e7, 1e6), lookAt: V3(-2e8, 5e7 + 50_000, 1e6), up: V3(0, 0, 1))
        let plan = ComfortFlight.makePlan(from: from, to: to, arrivalJd: jd)
        XCTAssertGreaterThan(plan.turnSeconds, 1.5)
        let a = plan.pose(at: plan.turnSeconds - 1e-6), b = plan.pose(at: plan.turnSeconds + 1e-6)
        XCTAssertLessThan(ComfortFlight.angle(viewDir(a), viewDir(b)), 1e-4)
        XCTAssertLessThan(length(a.position - b.position), 10)
    }

    func testOppositeTurnIsALevelYaw() {
        let from = CameraPose(position: .zero, lookAt: V3(1e6, 0, 0), up: V3(0, 0, 1))
        let to = CameraPose(position: V3(-9e7, 0, 0), lookAt: V3(-1e8, 0, 0), up: V3(0, 0, 1))
        let plan = ComfortFlight.makePlan(from: from, to: to, arrivalJd: jd)
        for k in 1..<10 {
            let d = viewDir(plan.pose(at: plan.turnSeconds * Double(k) / 10))
            XCTAssertLessThan(abs(d.z), 1e-9, "should turn level, not over the top")
        }
    }

    func testDwellDriftStartsAndEndsAtRest() {
        let T = 22.0, R = 3.0
        let dt = 1e-3
        XCTAssertEqual(ComfortFlight.dwellProgress(0, total: T, ramp: R), 0)
        XCTAssertLessThan((ComfortFlight.dwellProgress(dt, total: T, ramp: R)) / dt, 1e-4)
        XCTAssertLessThan((ComfortFlight.dwellProgress(T, total: T, ramp: R) - ComfortFlight.dwellProgress(T - dt, total: T, ramp: R)) / dt, 1e-4)
        XCTAssertEqual((ComfortFlight.dwellProgress(10 + dt, total: T, ramp: R) - ComfortFlight.dwellProgress(10, total: T, ramp: R)) / dt, 1, accuracy: 1e-6)
        XCTAssertEqual(ComfortFlight.dwellProgress(T, total: T, ramp: R), T - R, accuracy: 1e-9)
        var prev = 0.0
        for k in 1...2200 {
            let p = ComfortFlight.dwellProgress(Double(k) * 0.01, total: T, ramp: R)
            XCTAssertGreaterThanOrEqual(p + 1e-12, prev)
            XCTAssertLessThanOrEqual(p - prev, 0.01 + 1e-9)
            prev = p
        }
    }

    // MARK: Belt

    func testBeltIsRealScale() {
        let belt = AsteroidBelt()
        XCTAssertEqual(belt.asteroids.count, AsteroidBelt.defaultCount)
        let ds = belt.asteroids.map(\.diameterKm)
        XCTAssertGreaterThanOrEqual(ds.min()!, 8)
        XCTAssertLessThanOrEqual(ds.max()!, 300)
        XCTAssertLessThan(ds.sorted()[ds.count / 2], 15)   // most asteroids are small
        for s in belt.asteroids { XCTAssert((2.1...3.3).contains(s.a)) }
        let rmsI = (belt.asteroids.map { $0.i * $0.i }.reduce(0, +) / Double(ds.count)).squareRoot()
        XCTAssert((rad(7)...rad(14)).contains(rmsI), "rms inclination \(rmsI * 180 / .pi)°")
        // Deterministic layout.
        XCTAssertEqual(AsteroidBelt().asteroids[123].a, belt.asteroids[123].a)
    }

    /// Dense dotted ring: many asteroids in the 2.1–3.3 au band, no empty Kirkwood gap
    /// violations, thin in z, and the positions move with time.
    func testBeltIsADenseRingWithKirkwoodGaps() {
        let belt = AsteroidBelt()
        let pos = belt.positions(jd: jd)
        let r = pos.map { length($0) / Frames.au }
        XCTAssertGreaterThan(r.filter { $0 > 1.8 && $0 < 3.7 }.count, pos.count * 95 / 100)
        // Thickness: most asteroids within ±0.8 au of the ecliptic.
        XCTAssertGreaterThan(pos.filter { abs($0.z) / Frames.au < 0.8 }.count, pos.count * 90 / 100)
        // Kirkwood gaps: semi-major axes avoid 2.50 / 2.82 au.
        XCTAssertEqual(belt.asteroids.filter { abs($0.a - 2.502) < 0.025 || abs($0.a - 2.825) < 0.02 }.count, 0)
        // Angularly spread all round the Sun (every 30° sector populated).
        var sectors = Set<Int>()
        for p in pos { sectors.insert(Int((atan2(p.y, p.x) + .pi) / (.pi / 6)) % 12) }
        XCTAssertEqual(sectors.count, 12)
        let later = belt.positions(jd: jd + 200)
        XCTAssertGreaterThan(length(later[5] - pos[5]), 1e7)
    }

    /// Slow-fast-slow: gentle at both ends (no faster than the build-39 ramp), fast in the
    /// middle, and a long hop takes far less time than before (build 39: ~25 s).
    func testSlowFastSlowProfile() {
        let st = Ephemeris.state(jd: jd)
        let from = ScenicFraming.tourStopPose(id: .earth, state: st, distanceKm: ScenicFraming.tourStopDistance(.earth))
        let to = ScenicFraming.tourStopPose(id: .neptune, state: st, distanceKm: ScenicFraming.tourStopDistance(.neptune))
        let plan = ComfortFlight.makePlan(from: from, to: to, arrivalJd: jd)
        let t = plan.travelTimes, v = plan.travelSpeeds
        XCTAssertLessThan(plan.travelSeconds, 14, "travel \(plan.travelSeconds)s")
        XCTAssertGreaterThan(v.max()!, 2.0)
        XCTAssertLessThanOrEqual(v.max()!, ComfortFlight.maxZoomRate + 1e-9)
        let T = plan.travelSeconds
        for k in 0..<t.count {
            // Departure: speed never above the gentle ramp (0.3 e-fold/s per second) for the first 2 s.
            if t[k] <= 2.0 { XCTAssertLessThanOrEqual(v[k], ComfortFlight.endZoomAccel * t[k] * 1.1 + 1e-6) }
            // Arrival: mirror.
            if T - t[k] <= 2.0 { XCTAssertLessThanOrEqual(v[k], ComfortFlight.endZoomAccel * (T - t[k]) * 1.1 + 1e-6) }
        }
        // Fast middle: much faster than the ends.
        XCTAssertGreaterThan(v[t.count / 2], 4 * v[t.firstIndex { $0 > 1.0 }!])
        // Monotone time, ends at rest.
        XCTAssertEqual(v.first!, 0); XCTAssertEqual(v.last!, 0)
        for k in 1..<t.count { XCTAssertGreaterThanOrEqual(t[k], t[k - 1]) }
        // Pose is continuous and the path stays on the straight line.
        var prev = plan.pose(at: 0)
        for k in 1...Int(plan.duration * 60) {
            let p = plan.pose(at: Double(k) / 60)
            if Double(k) / 60 > plan.turnSeconds {
                let d = to.position - from.position
                let off = length(cross(p.position - from.position, normalize(d)))
                XCTAssertLessThan(off, 1e-3 * length(d) + 1)
            }
            XCTAssertLessThan(ComfortFlight.angle(viewDir(prev), viewDir(p)) * 60, ComfortFlight.maxTurnRate * 1.05)
            prev = p
        }
    }

    /// Why the origin must be the camera: a Float scene position a few million units from the
    /// origin moves in coarse steps, so a camera creeping away from a planet shakes it.
    func testFloatOriginQuantisation() {
        let far = Float(4.5e6)   // Neptune's distance in 1000 km units
        let step = far.ulp
        XCTAssertGreaterThan(step, 0.25)    // ≥ 250 km jumps next to a ~25 000 km planet
        let near = Float(30)                // camera-relative: planet ~30 units away
        XCTAssertLessThan(near.ulp, 1e-5)
    }
}

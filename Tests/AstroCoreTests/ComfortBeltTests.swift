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

    func testBeltInvisibleFromFarAndVisibleClose() {
        let belt = AsteroidBelt()
        let pos = belt.positions(jd: jd)
        let st = Ephemeris.state(jd: jd)
        let sun = st[.sun]
        // From a 53 au overview, from 8 au above the Sun, from Saturn and Neptune: nothing.
        let over = V3(0.4, 0.3, 0.8) * (53 * Frames.au / length(V3(0.4, 0.3, 0.8)))
        let above = V3(0, 0, 1.25e9)
        for cam in [over, above, st[.saturn] - sun, st[.neptune] - sun] {
            XCTAssertEqual(belt.visible(positions: pos, camera: cam).count, 0)
        }
        // From Earth: at most a handful of faint ones (no band).
        let fromEarth = belt.visible(positions: pos, camera: st[.earth] - sun)
        XCTAssertLessThan(fromEarth.count, 25)
        // From inside the belt (Ceres, Vesta): a scattering of points.
        for id in [BodyID.ceres, .vesta] {
            XCTAssertGreaterThan(belt.visible(positions: pos, camera: st[id] - sun).count, 3)
        }
        // Next to the biggest asteroid (2 million km): it shows.
        let big = belt.asteroids.indices.max { belt.asteroids[$0].diameterKm < belt.asteroids[$1].diameterKm }!
        let p = pos[big]
        let cam = p + normalize(-p) * 2e6
        let vis = belt.visible(positions: pos, camera: cam)
        XCTAssert(vis.contains { $0.index == big })
        // Fade is smooth: brightness is continuous in magnitude, 0 at the limit.
        XCTAssertEqual(AsteroidBelt.brightness(magnitude: AsteroidBelt.limitMagnitude), 0)
        XCTAssertGreaterThan(AsteroidBelt.brightness(magnitude: AsteroidBelt.fullMagnitude), 0.2)
        var prev = AsteroidBelt.brightness(magnitude: 9)
        for k in 0...600 {
            let m = 9 - Double(k) * 0.01
            let b = AsteroidBelt.brightness(magnitude: m)
            XCTAssertLessThan(abs(b - prev), 0.02)
            prev = b
        }
    }

    func testBeltCullMatchesExactMagnitude() {
        let belt = AsteroidBelt(count: 2000)
        let pos = belt.positions(jd: jd)
        let cam = pos[10] + V3(3e6, -1e6, 5e5)
        let fast = Set(belt.visible(positions: pos, camera: cam).map(\.index))
        for (k, s) in belt.asteroids.enumerated() {
            let m = AsteroidBelt.apparentMagnitude(h: s.h, asteroid: pos[k], camera: cam)
            XCTAssertEqual(fast.contains(k), m < AsteroidBelt.limitMagnitude)
        }
    }
}

import XCTest
import simd
@testable import AstroCore

/// Anti-motion-sickness tour flight (build 39+), near plane and the turn/travel/dwell timing.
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

    /// Yaw (horizontal) finishes before pitch (vertical) starts; the two never run together,
    /// so the view does not swing diagonally. No roll.
    func testYawThenPitchIsSequential() {
        let from = CameraPose(position: .zero, lookAt: V3(1e6, 0, 0), up: V3(0, 0, 1))
        let to = CameraPose(position: V3(-8e7, 4e7, 3e7), lookAt: V3(-8e7, 4e7, 3e7) + V3(-2e4, 1e4, 3e4), up: V3(0, 0, 1))
        let plan = ComfortFlight.makePlan(from: from, to: to, arrivalJd: jd)
        XCTAssertGreaterThan(plan.yawSeconds, 0.5)
        XCTAssertGreaterThan(plan.pitchSeconds, 0.3)
        let up = V3(0, 0, 1)
        func el(_ p: CameraPose) -> Double {
            let d = viewDir(p)
            return asin(max(-1, min(1, dot(d, up))))
        }
        func az(_ p: CameraPose) -> Double {
            let d = viewDir(p)
            return atan2(d.y, d.x)
        }
        let el0 = el(from), az1 = az(plan.pose(at: plan.yawSeconds))
        let fps = 60.0
        var both = 0
        for k in 1...Int((plan.turnSeconds * fps).rounded(.up)) {
            let t0 = Double(k - 1) / fps, t1 = min(plan.turnSeconds, Double(k) / fps)
            let p0 = plan.pose(at: t0), p1 = plan.pose(at: t1)
            let dAz = abs(az(p1) - az(p0)), dEl = abs(el(p1) - el(p0))
            let turningYaw = dAz * fps > 0.05
            let turningPitch = dEl * fps > 0.05
            if turningYaw && turningPitch { both += 1 }
            // No roll: up stays in the plane of world-up and the view dir.
            XCTAssertLessThan(abs(dot(p1.up, viewDir(p1))), 1e-6)
            if t1 <= plan.yawSeconds + 1e-6 {
                XCTAssertEqual(el(p1), el0, accuracy: 2e-3, "pitch moved during yaw at t=\(t1)")
            }
            if t0 >= plan.yawSeconds - 1e-6 {
                XCTAssertEqual(az(p1), az1, accuracy: 2e-3, "yaw moved during pitch at t=\(t1)")
            }
        }
        XCTAssertEqual(both, 0, "yaw and pitch ran at the same time in \(both) frames")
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

    /// Slow-fast-slow with a jerk-limited departure: the body being left recedes with the
    /// ramp rate ≤ departGain·φ^(2/3), the arrival keeps the gentle profile, the middle is fast,
    /// and a long hop is far quicker than build 39 (~25 s).
    func testSlowFastSlowProfile() {
        let st = Ephemeris.state(jd: jd)
        let from = ScenicFraming.tourStopPose(id: .earth, state: st, distanceKm: ScenicFraming.tourStopDistance(.earth))
        let to = ScenicFraming.tourStopPose(id: .neptune, state: st, distanceKm: ScenicFraming.tourStopDistance(.neptune))
        let plan = ComfortFlight.makePlan(from: from, to: to, arrivalJd: jd)
        XCTAssertLessThan(plan.travelSeconds, 6.5, "travel \(plan.travelSeconds)s")
        XCTAssertGreaterThan(plan.travelSeconds, 5.0, "travel \(plan.travelSeconds)s")
        XCTAssertEqual(plan.travelSpeeds.first, 0); XCTAssertEqual(plan.travelSpeeds.last, 0)
        for k in 1..<plan.travelTimes.count {
            XCTAssertGreaterThan(plan.travelTimes[k], plan.travelTimes[k - 1])
            XCTAssertGreaterThan(plan.travelX[k], plan.travelX[k - 1])
        }
        let r0 = length(from.position - from.lookAt), r1 = length(to.position - to.lookAt)
        let fps = 120.0, tt = plan.turnSeconds, T = plan.travelSeconds
        func logs(_ t: Double) -> (Double, Double) {
            let p = plan.pose(at: tt + t).position
            return (log((length(p - from.position) + r0) / r0), log((length(p - to.position) + r1) / r1))
        }
        var prev = logs(0)
        var rates: [Double] = [], phiS: [Double] = [], phiG: [Double] = []
        let n = Int(T * fps)
        for k in 1...n {
            let cur = logs(Double(k) / fps)
            rates.append((cur.0 - prev.0) * fps)          // growth of the distance to the body left
            phiS.append(prev.0); phiG.append(cur.1)
            prev = cur
        }
        let departRate = rates
        let arrivalRate = zip(0..<n, phiG).map { k, _ in
            let a = logs(Double(k) / fps).1, b = logs(Double(k + 1) / fps).1
            return (a - b) * fps                           // shrink of the distance to the goal
        }
        XCTAssertLessThanOrEqual(departRate.max()!, ComfortFlight.maxZoomRate * 1.02)
        XCTAssertGreaterThan(arrivalRate.max()!, 2.0)       // fast middle
        for k in 0..<n {
            let departCap = max(ComfortFlight.departGain * pow(phiS[k] + 1e-3, 2.0 / 3.0),
                                ComfortFlight.endSpeed(phiS[k]))
            XCTAssertLessThanOrEqual(departRate[k], departCap * 1.1 + 0.05,
                                     "depart rate \(departRate[k]) at φ \(phiS[k])")
            XCTAssertLessThanOrEqual(arrivalRate[k], ComfortFlight.endSpeed(phiG[k]) * 1.1 + 0.05,
                                     "arrival rate \(arrivalRate[k]) at φ \(phiG[k])")
        }
        // Close-in departure stays gentle (the first 0.7 e-folds, before the mid rise).
        for k in 0..<n where phiS[k] < 0.7 { XCTAssertLessThan(departRate[k], 1.0, "close depart \(departRate[k]) at φ \(phiS[k])") }
        // Jerk of the close-in law only (mid cruise is allowed to be abrupt by design).
        // Window 0.2 s so 120 fps quantisation is invisible. Bound is tight: the φ^{2/3}
        // start and the gentle arrival are both C1 / jerk-limited.
        var jerks = [Double]()
        let w = 24
        for k in (2 * w)..<n {
            let series: [Double]
            let phi: [Double]
            if 0.15 < phiS[k] && phiS[k] < 0.50 && 0.15 < phiS[k - 2 * w] && phiS[k - 2 * w] < 0.50 {
                series = departRate; phi = phiS
            } else if 0.15 < phiG[k] && phiG[k] < 0.50 && 0.15 < phiG[k - 2 * w] && phiG[k - 2 * w] < 0.50 {
                series = arrivalRate; phi = phiG
            } else { continue }
            let a1 = (series[k] - series[k - w]) / (Double(w) / fps)
            let a0 = (series[k - w] - series[k - 2 * w]) / (Double(w) / fps)
            jerks.append(abs(a1 - a0) / (Double(w) / fps))
        }
        XCTAssertFalse(jerks.isEmpty, "no close-in samples")
        XCTAssertLessThan(jerks.max() ?? 0, 4.0, "close-in jerk \(jerks.max() ?? 0)")
        // Straight line and continuous orientation.
        var pp = plan.pose(at: 0)
        for k in 1...Int(plan.duration * 60) {
            let p = plan.pose(at: Double(k) / 60)
            if Double(k) / 60 > tt {
                let d = to.position - from.position
                XCTAssertLessThan(length(cross(p.position - from.position, normalize(d))), 1e-3 * length(d) + 1)
            }
            XCTAssertLessThan(ComfortFlight.angle(viewDir(pp), viewDir(p)) * 60, ComfortFlight.maxTurnRate * 1.05)
            pp = p
        }
    }

    /// Short hops (a moon beside its planet) also leave and arrive gently and finish.
    func testShortHop() {
        let st = Ephemeris.state(jd: jd)
        for (a, b) in [(BodyID.io, BodyID.europa), (.moon, .earth), (.titan, .saturn)] {
            let from = ScenicFraming.tourStopPose(id: a, state: st, distanceKm: ScenicFraming.tourStopDistance(a))
            let to = ScenicFraming.tourStopPose(id: b, state: st, distanceKm: ScenicFraming.tourStopDistance(b))
            let plan = ComfortFlight.makePlan(from: from, to: to, arrivalJd: jd)
            XCTAssertGreaterThan(plan.travelSeconds, 1)
            XCTAssertLessThan(plan.travelSeconds, 15)
            XCTAssertEqual(length(plan.pose(at: plan.duration).position - to.position), 0, accuracy: 1)
        }
    }

    /// Root cause of "the planet goes see-through when leaving": the near plane followed the
    /// look distance, which is the far destination during a flight, so the planet just left was
    /// inside (and cut open by) the near plane. `DepthRange` bounds it by the nearest surface.
    func testNearPlaneNeverCutsTheBodyBeingLeft() {
        let st = Ephemeris.state(jd: jd)
        let a = BodyID.jupiter, b = BodyID.neptune
        let from = ScenicFraming.tourStopPose(id: a, state: st, distanceKm: ScenicFraming.tourStopDistance(a))
        let to = ScenicFraming.tourStopPose(id: b, state: st, distanceKm: ScenicFraming.tourStopDistance(b))
        let plan = ComfortFlight.makePlan(from: from, to: to, arrivalJd: jd)
        func legacy(_ z: Double) -> Double { max(1e-5, min(z * 0.04, max(z * 0.0003, 0.05))) }
        var legacyCut = false
        let steps = Int(plan.duration * 30)
        for k in 0...steps {
            let pose = plan.pose(at: Double(k) / 30)
            let look = length(pose.lookAt - pose.position) / 1000
            var nearest = Double.infinity
            for body in Catalog.all {
                nearest = min(nearest, length(st[body.id] - pose.position) / 1000 - body.radiusKm * 2.6 / 1000)
            }
            let near = DepthRange.near(lookDistance: look, nearestSurface: nearest)
            for body in Catalog.all {
                let d = length(st[body.id] - pose.position) / 1000
                XCTAssertLessThan(near * 1.1, max(d, 1e-9), "\(body.id) clipped at step \(k)")
                // The body's own sphere is never cut: near < surface distance when outside it.
                let surf = d - body.radiusKm / 1000
                if surf > 0.1 { XCTAssertLessThan(near, surf) }
            }
            if legacy(look) > length(st[a] - pose.position) / 1000 { legacyCut = true }
        }
        XCTAssertTrue(legacyCut, "the old formula should have clipped the departed planet")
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

/// Small deterministic generator for the tests.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

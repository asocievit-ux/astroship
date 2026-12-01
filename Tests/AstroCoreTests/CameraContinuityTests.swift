import XCTest
import simd
@testable import AstroCore

/// No teleport: camera position and orientation stay continuous for tour and picker
/// flights, including a moving destination and the last-frame handoff onto the arrival pose.
final class CameraContinuityTests: XCTestCase {

    private func sample(from: CameraPose, to: CameraPose, fps: Double = 60) -> (maxStep: Double, maxLook: Double, T: Double) {
        let T = TourFlight.duration(from: from, to: to)
        let n = max(Int((T * fps).rounded(.up)), 2)
        var prev = TourFlight.interpolate(from: from, to: to, t: 0, duration: T)
        var maxStep = 0.0
        var maxLook = 0.0
        for i in 1...n {
            let u = Double(i) / Double(n)
            let pose = TourFlight.interpolate(from: from, to: to, t: u, duration: T)
            maxStep = max(maxStep, length(pose.position - prev.position))
            let a = normalize(prev.lookAt - prev.position)
            let b = normalize(pose.lookAt - pose.position)
            maxLook = max(maxLook, acos(min(1, max(-1, dot(a, b)))))
            prev = pose
        }
        return (maxStep, maxLook, T)
    }

    func testPathUIsMonotoneEndsAtOneAndCruisesAtPeakSpeed() {
        let T = 5.5
        XCTAssertEqual(TourFlight.pathU(0, duration: T), 0, accuracy: 1e-12)
        XCTAssertEqual(TourFlight.pathU(1, duration: T), 1, accuracy: 1e-12)
        var prev = 0.0
        for i in 1...220 {
            let u = Double(i) / 220
            let s = TourFlight.pathU(u, duration: T)
            XCTAssertGreaterThanOrEqual(s + 1e-12, prev)
            prev = s
        }
        // Mid-cruise: ds/dt equals cruisePathSpeed.
        let midT = 2.5 / T
        let dt = 1e-4
        let ds = TourFlight.pathU(midT + dt / T, duration: T) - TourFlight.pathU(midT, duration: T)
        XCTAssertEqual(ds / dt, TourFlight.cruisePathSpeed(duration: T), accuracy: 1e-3)
    }

    func testMaxPerFrameDisplacementIsBoundedByCruiseSpeed() {
        let from = CameraPose(position: V3(1e8, 4e7, 2e7), lookAt: V3(0, 1e7, 0), up: V3(0, 0, 1))
        let to = CameraPose(position: V3(20_000, 0, 0), lookAt: V3(0, 0, 0), up: V3(0, 0, 1))
        let fps = 60.0
        let (maxStep, maxLook, T) = sample(from: from, to: to, fps: fps)
        let span = length(to.position - from.position)
        let bound = span * TourFlight.cruisePathSpeed(duration: T) / fps * 1.15
        XCTAssertLessThan(maxStep, bound, "jump of \(maxStep) km exceeds cruise bound \(bound)")
        XCTAssertGreaterThan(maxStep, 0)
        // Orientation also has no single-frame whip. 15°/frame would be a teleport.
        XCTAssertLessThan(maxLook, 8 * .pi / 180)
        let end = TourFlight.interpolate(from: from, to: to, t: 1, duration: T)
        XCTAssertEqual(length(end.position - to.position), 0, accuracy: 1e-6)
        XCTAssertEqual(length(end.lookAt - to.lookAt), 0, accuracy: 1e-6)
    }

    func testMovingDestinationDoesNotTeleport() {
        let from = CameraPose(position: V3(1.5e8, 0, 0), lookAt: V3(8e7, 0, 0), up: V3(0, 0, 1))
        let body0 = V3(0, 0, 0)
        let dir = normalize(V3(1, 0.1, 0.05))
        let dist = 30_000.0
        let vel = V3(0, 12_000, 0)   // km/s of the target, exaggerated
        let to0 = CameraPose(position: body0 + dir * dist, lookAt: body0, up: V3(0, 0, 1))
        let T = TourFlight.duration(from: from, to: to0)
        let fps = 60.0
        let n = max(Int((T * fps).rounded(.up)), 2)
        var prev = TourFlight.approach(from: from, to: to0, t: 0, duration: T)
        var maxStep = 0.0
        for i in 1...n {
            let time = T * Double(i) / Double(n)
            let body = body0 + vel * time
            let to = CameraPose(position: body + dir * dist, lookAt: body, up: V3(0, 0, 1))
            let pose = TourFlight.approach(from: from, to: to, t: Double(i) / Double(n), duration: T)
            let step = length(pose.position - prev.position)
            maxStep = max(maxStep, step)
            prev = pose
        }
        let span = length(to0.position - from.position)
        let bodyStep = length(vel) * T / Double(n)
        let bound = span * TourFlight.cruisePathSpeed(duration: T) / fps * 1.15 + bodyStep * 1.2
        XCTAssertLessThan(maxStep, bound, "moving-target jump \(maxStep) exceeds \(bound)")
        let bodyEnd = body0 + vel * T
        let end = TourFlight.approach(from: from,
                                      to: CameraPose(position: bodyEnd + dir * dist, lookAt: bodyEnd, up: V3(0, 0, 1)),
                                      t: 1, duration: T)
        XCTAssertEqual(length(end.lookAt - bodyEnd), 0, accuracy: 1)
        XCTAssertEqual(length(end.position - bodyEnd), dist, accuracy: 1)
    }

    func testArrivalHandoffMatchesSettledStart() {
        // t = 1 equals the live destination, which is also settled(t: 0) for a stop.
        let st = Ephemeris.state(jd: 2_461_000)
        let d = max(Catalog.body(.earth).radiusKm * 8, 1_000)
        let to = ScenicFraming.tourStopPose(id: .earth, state: st, distanceKm: d)
        let from = CameraPose(position: st[.mars] + V3(0, 0, 1e6), lookAt: st[.mars], up: V3(0, 0, 1))
        let end = TourFlight.interpolate(from: from, to: to, t: 1)
        XCTAssertEqual(length(end.position - to.position), 0, accuracy: 1e-6)
        XCTAssertEqual(length(end.lookAt - to.lookAt), 0, accuracy: 1e-6)
        XCTAssertGreaterThan(dot(normalize(end.up), normalize(to.up)), 0.999)
    }

    func testMoonFinalApproachKeepsParentInFrame() {
        let st = Ephemeris.state(jd: 2_461_000)
        let pairs: [(BodyID, BodyID)] = [(.phobos, .mars), (.titan, .saturn)]
        let halfFov = ScenicFraming.fovY / 2
        for (moon, parent) in pairs {
            let d = max(Catalog.body(moon).radiusKm * 8, 200)
            let to = ScenicFraming.tourStopPose(id: moon, state: st, distanceKm: d)
            let from = CameraPose(position: st[.earth] + V3(0, 0, 4e6), lookAt: st[.earth], up: V3(0, 0, 1))
            let T = TourFlight.duration(from: from, to: to)
            let arrivalDist = max(length(to.position - st[moon]), 1)
            // Look is already on the moon for the whole last second.
            let late = TourFlight.interpolate(from: from, to: to, t: (T - 0.5) / T, duration: T)
            XCTAssertEqual(length(late.lookAt - st[moon]), 0, accuracy: 1, "\(moon) look not settled in the last 0.5 s")
            // Visual final approach: once the camera is close to the arrival pose
            // (within a few arrival distances), the parent stays inside the FOV.
            // The last wall-clock second of a 9 AU hop is still far from the moon.
            var sawClose = false
            for k in 0...40 {
                let u = 0.80 + 0.20 * Double(k) / 40
                let pose = TourFlight.interpolate(from: from, to: to, t: u, duration: T)
                let dist = length(pose.position - to.position)
                guard dist <= 5 * arrivalDist else { continue }
                sawClose = true
                let look = normalize(pose.lookAt - pose.position)
                let parentAng = acos(min(1, max(-1, dot(look, normalize(st[parent] - pose.position)))))
                XCTAssertLessThan(parentAng, halfFov + 8 * .pi / 180,
                                  "\(moon): parent not in frame at u=\(u), dist=\(dist)")
            }
            XCTAssertTrue(sawClose, "\(moon): never entered the close-approach window")
            // Arrival itself is the tighter tour-stop framing.
            let look = normalize(to.lookAt - to.position)
            let parentAng = acos(min(1, max(-1, dot(look, normalize(st[parent] - to.position)))))
            XCTAssertLessThan(parentAng, halfFov + 2 * .pi / 180, "\(moon) arrival parent not in frame")
        }
    }

    func testHelixOpeningLooksAlongTheSunsMotion() {
        let st = Ephemeris.state(jd: 2_461_000)
        let pose = ScenicFraming.helixOpeningPose(state: st)
        XCTAssertEqual(length(pose.lookAt - st[.sun]), 0, accuracy: 1)
        XCTAssertEqual(length(pose.position - st[.sun]), ScenicFraming.helixOpeningDistanceKm, accuracy: 1)
        let ahead = normalize(pose.lookAt - pose.position)
        let v = normalize(GalacticMotion.velocityEcliptic)
        // 16° above the ecliptic, otherwise looking along the velocity.
        XCTAssertGreaterThan(dot(ahead, v), 0.95)
    }
}

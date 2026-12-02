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
        // Mid-cruise (after the 1 s ease-in, before the 3 s ease-out): ds/dt equals cruisePathSpeed.
        let midT = (TourFlight.easeInSeconds + 0.5) / T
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
        XCTAssertEqual(length(end.position - to.position), 0, accuracy: 1)
        XCTAssertEqual(length(end.lookAt - to.lookAt), 0, accuracy: 1)
    }

    func testMovingDestinationDoesNotTeleport() {
        let from = CameraPose(position: V3(1.5e8, 0, 0), lookAt: V3(8e7, 0, 0), up: V3(0, 0, 1))
        let body0 = V3(0, 0, 0)
        let dir = normalize(V3(1, 0.1, 0.05))
        let dist = 30_000.0
        let vel = V3(0, 12_000, 0)   // km/s of the target, exaggerated
        let to0 = CameraPose(position: body0 + dir * dist, lookAt: body0, up: V3(0, 0, 1))
        let T = TourFlight.approachDuration(from: from, to: to0)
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
        XCTAssertEqual(length(end.position - to.position), 0, accuracy: 1)
        XCTAssertEqual(length(end.lookAt - to.lookAt), 0, accuracy: 1)
        XCTAssertGreaterThan(dot(normalize(end.up), normalize(to.up)), 0.999)
    }

    func testMoonFinalApproachKeepsParentInFrame() {
        let st = Ephemeris.state(jd: 2_461_000)
        let pairs: [(BodyID, BodyID)] = [(.phobos, .mars), (.titan, .saturn)]
        let halfFov = ScenicFraming.fovY / 2
        for (moon, parent) in pairs {
            let d = max(Catalog.body(moon).radiusKm * 8, 200)
            let to = ScenicFraming.tourStopPose(id: moon, state: st, distanceKm: d)
            // Last stretch: pull in along the arrival axis so the globe grows and the
            // parent stays behind the moon. (A 9 AU hop is still far from the moon
            // until the final moments of a straight-line flight.)
            var back = to.position - st[moon]
            if length(back) < 1 { back = V3(1, 0, 0) }
            back = normalize(back)
            let from = CameraPose(position: st[moon] + back * (d * 3), lookAt: st[moon], up: to.up)
            let T = TourFlight.duration(from: from, to: to)
            for k in 0...20 {
                let u = Double(k) / 20
                let pose = TourFlight.interpolate(from: from, to: to, t: u, duration: T)
                let look = normalize(pose.lookAt - pose.position)
                XCTAssertGreaterThan(dot(look, normalize(st[moon] - pose.position)), 0.995)
                let parentAng = acos(min(1, max(-1, dot(look, normalize(st[parent] - pose.position)))))
                XCTAssertLessThan(parentAng, halfFov + 4 * .pi / 180,
                                  "\(moon): parent not in frame at u=\(u)")
            }
            let look = normalize(to.lookAt - to.position)
            let parentAng = acos(min(1, max(-1, dot(look, normalize(st[parent] - to.position)))))
            XCTAssertLessThan(parentAng, halfFov + 2 * .pi / 180, "\(moon) arrival parent not in frame")
        }
    }

    func testTourEaseOutIsThreeSecondsAndCreepsIn() {
        XCTAssertEqual(TourFlight.easeInSeconds, 1.0, accuracy: 1e-12)
        XCTAssertEqual(TourFlight.easeOutSeconds, 3.0, accuracy: 1e-12)
        XCTAssertEqual(TourFlight.pickerEaseOutSeconds, 2.5, accuracy: 1e-12)
        XCTAssertGreaterThan(TourFlight.easeOutSeconds, TourFlight.pickerEaseOutSeconds)

        let from = CameraPose(position: V3(1e8, 4e7, 2e7), lookAt: V3(0, 1e7, 0), up: V3(0, 0, 1))
        let to = CameraPose(position: V3(20_000, 0, 0), lookAt: V3(0, 0, 0), up: V3(0, 0, 1))
        let T = TourFlight.duration(from: from, to: to)
        XCTAssertEqual(T, TourFlight.easeInSeconds + TourFlight.easeOutSeconds
                       + TourFlight.cruiseTime(from: from, to: to), accuracy: 1e-12)
        // Shortest hop is 1 + 3 + 1.5 s; longest is 1 + 3 + 5 s.
        XCTAssertGreaterThanOrEqual(T, 5.5 - 1e-9)
        XCTAssertLessThanOrEqual(T, 9.0 + 1e-9)

        // Last 0.05 s covers far less than a mid-cruise 0.05 s (creep-in).
        let uCruise = (TourFlight.easeInSeconds + 0.4) / T
        let mid = length(TourFlight.interpolate(from: from, to: to, t: uCruise + 0.05 / T, duration: T).position
                         - TourFlight.interpolate(from: from, to: to, t: uCruise, duration: T).position)
        let late = length(TourFlight.interpolate(from: from, to: to, t: 1, duration: T).position
                          - TourFlight.interpolate(from: from, to: to, t: (T - 0.05) / T, duration: T).position)
        XCTAssertGreaterThan(mid, late * 8)

        // The last third of the 3 s ease-out covers less path than the first third.
        let tOut = T - TourFlight.easeOutSeconds
        let first = length(TourFlight.interpolate(from: from, to: to, t: (tOut + 1.0) / T, duration: T).position
                           - TourFlight.interpolate(from: from, to: to, t: tOut / T, duration: T).position)
        let last = length(TourFlight.interpolate(from: from, to: to, t: 1, duration: T).position
                          - TourFlight.interpolate(from: from, to: to, t: (T - 1.0) / T, duration: T).position)
        XCTAssertGreaterThan(first, last * 2)

        let end = TourFlight.interpolate(from: from, to: to, t: 1, duration: T)
        XCTAssertEqual(length(end.position - to.position), 0, accuracy: 1)
        XCTAssertEqual(length(end.lookAt - to.lookAt), 0, accuracy: 1)

        // Look-at finishes easing when the position ease-out begins, then holds.
        let atOut = TourFlight.interpolate(from: from, to: to, t: tOut / T, duration: T)
        XCTAssertEqual(length(atOut.lookAt - to.lookAt), 0, accuracy: 1)
    }

    func testPickerEaseOutIsLongerAndStillContinuous() {
        let from = CameraPose(position: V3(1e8, 4e7, 2e7), lookAt: V3(0, 1e7, 0), up: V3(0, 0, 1))
        let to = CameraPose(position: V3(20_000, 0, 0), lookAt: V3(0, 0, 0), up: V3(0, 0, 1))
        let T = TourFlight.approachDuration(from: from, to: to)
        XCTAssertEqual(T, TourFlight.easeInSeconds + TourFlight.pickerEaseOutSeconds
                       + TourFlight.cruiseTime(from: from, to: to), accuracy: 1e-12)
        XCTAssertGreaterThan(TourFlight.pickerEaseOutSeconds, 2)
        XCTAssertLessThanOrEqual(TourFlight.pickerEaseOutSeconds, 3)
        // Zero end speed: last 0.05 s covers far less than a mid-cruise 0.05 s.
        let u0 = (T - TourFlight.pickerEaseOutSeconds - 0.4) / T   // still in cruise
        let mid = length(TourFlight.approach(from: from, to: to, t: u0 + 0.05 / T, duration: T).position
                         - TourFlight.approach(from: from, to: to, t: u0, duration: T).position)
        let late = length(TourFlight.approach(from: from, to: to, t: 1, duration: T).position
                          - TourFlight.approach(from: from, to: to, t: (T - 0.05) / T, duration: T).position)
        XCTAssertGreaterThan(mid, late * 4)
        let end = TourFlight.approach(from: from, to: to, t: 1, duration: T)
        XCTAssertEqual(length(end.position - to.position), 0, accuracy: 1)
        XCTAssertEqual(length(end.lookAt - to.lookAt), 0, accuracy: 1)
    }

    func testLaunchOverviewAnglesStaySixteenDegrees() {
        XCTAssertEqual(ScenicFraming.helixOpeningPitch, 16 * .pi / 180, accuracy: 1e-9)
        let (_, pitch) = ScenicFraming.helixOpeningAngles()
        XCTAssertEqual(pitch, ScenicFraming.helixOpeningPitch, accuracy: 1e-9)
    }
}

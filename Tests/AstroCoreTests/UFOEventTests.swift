
import XCTest
@testable import AstroCore

final class UFOEventTests: XCTestCase {
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    private func date(_ h: Int, _ m: Int, _ s: Int) -> Date {
        var d = DateComponents()
        d.calendar = cal
        d.timeZone = cal.timeZone
        d.year = 2026; d.month = 12; d.day = 4
        d.hour = h; d.minute = m; d.second = s
        return cal.date(from: d)!
    }

    func testActiveAtHourAndHalfHour() {
        XCTAssertTrue(UFOEvent.isActive(at: date(7, 0, 0), calendar: cal))
        XCTAssertTrue(UFOEvent.isActive(at: date(7, 0, 29), calendar: cal))
        XCTAssertFalse(UFOEvent.isActive(at: date(7, 0, 30), calendar: cal))
        XCTAssertTrue(UFOEvent.isActive(at: date(7, 30, 0), calendar: cal))
        XCTAssertTrue(UFOEvent.isActive(at: date(7, 30, 15), calendar: cal))
        XCTAssertFalse(UFOEvent.isActive(at: date(7, 30, 30), calendar: cal))
        XCTAssertFalse(UFOEvent.isActive(at: date(7, 29, 59), calendar: cal))
        // Opening mid-window still shows the event.
        XCTAssertTrue(UFOEvent.isActive(at: date(19, 0, 12), calendar: cal))
    }

    func testOpacityFadesAndDropsAfterThirtySeconds() {
        XCTAssertEqual(UFOEvent.opacity(at: date(7, 0, 0), calendar: cal), 0, accuracy: 1e-3)
        XCTAssertEqual(UFOEvent.opacity(at: date(7, 0, 1), calendar: cal), 0.5, accuracy: 0.05)
        XCTAssertEqual(UFOEvent.opacity(at: date(7, 0, 10), calendar: cal), 1, accuracy: 1e-6)
        XCTAssertGreaterThan(UFOEvent.opacity(at: date(7, 0, 29), calendar: cal), 0)
        XCTAssertLessThan(UFOEvent.opacity(at: date(7, 0, 29), calendar: cal), 0.6)
        XCTAssertEqual(UFOEvent.opacity(at: date(7, 0, 30), calendar: cal), 0, accuracy: 1e-9)
        XCTAssertEqual(UFOEvent.planets.count, 8)
    }
}

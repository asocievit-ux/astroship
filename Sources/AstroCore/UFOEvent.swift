import Foundation

/// Half-hourly visitor: at every :00 and :30 on the device's local clock a craft appears
/// beside each of the eight planets for `durationSeconds`. Opening the app mid-window still
/// shows the remaining time. `nowOverride` pins the clock for screenshots and tests.
public enum UFOEvent: Sendable {
    public static let durationSeconds: TimeInterval = 30
    public static let planets: [BodyID] = [
        .mercury, .venus, .earth, .mars, .jupiter, .saturn, .uranus, .neptune
    ]

    /// When set, `now()` returns this instant instead of the wall clock.
    nonisolated(unsafe) public static var nowOverride: Date?

    /// Screenshot-only (`-shot ufoearth` / `-shot ufosaturn`). When set, that planet's
    /// saucer is placed on the camera-facing side, offset sideways so it is not hidden
    /// behind the globe. Nil for normal launches.
    nonisolated(unsafe) public static var screenshotBesideCamera: BodyID?

    public static func now() -> Date { nowOverride ?? Date() }

    /// Seconds since the last :00 or :30 in `calendar` (device locale/time zone by default).
    public static func elapsed(at date: Date, calendar: Calendar = .current) -> TimeInterval {
        let m = calendar.component(.minute, from: date)
        let s = calendar.component(.second, from: date)
        let ns = calendar.component(.nanosecond, from: date)
        return TimeInterval((m % 30) * 60 + s) + TimeInterval(ns) / 1_000_000_000
    }

    public static func isActive(at date: Date, calendar: Calendar = .current) -> Bool {
        elapsed(at: date, calendar: calendar) < durationSeconds
    }

    /// Opacity 0…1 with a 2 s fade at each end of the window.
    public static func opacity(at date: Date, calendar: Calendar = .current) -> Double {
        let t = elapsed(at: date, calendar: calendar)
        if t < 0 || t >= durationSeconds { return 0 }
        let fade = 2.0
        if t < fade { return t / fade }
        if t > durationSeconds - fade { return max(0, (durationSeconds - t) / fade) }
        return 1
    }
}

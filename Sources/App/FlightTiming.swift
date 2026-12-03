import Foundation

/// User-adjustable tour and flight timing (Settings). Defaults match build 43 behaviour:
/// the stored turn and travel seconds are a guide for Earth→Neptune; every other leg is
/// scaled from its build-43 duration. Dwell is the stop length at each tour body.
enum FlightTiming {
    static let turnKey = "flight.turnSeconds"
    static let travelKey = "flight.travelSeconds"
    static let dwellKey = "tour.dwellSeconds"
    static let ufoKey = "ufo.eventEnabled"

    /// Nominal Earth→Neptune turn (build 43 is 1.46 s); slider default, scale = value / this.
    static let defaultTurn = 1.5
    /// Nominal Earth→Neptune travel (build 43 is 5.79 s).
    static let defaultTravel = 5.8
    static let defaultDwell = 22.0

    static let turnRange = 0.5...5.0
    static let travelRange = 2.0...30.0
    static let dwellRange = 5.0...120.0
    static let turnStep = 0.1
    static let travelStep = 0.1
    static let dwellStep = 1.0

    static var turnSeconds: Double { clamped(Self.value(turnKey, defaultTurn), turnRange) }
    static var travelSeconds: Double { clamped(Self.value(travelKey, defaultTravel), travelRange) }
    static var dwellSeconds: Double { clamped(Self.value(dwellKey, defaultDwell), dwellRange) }

    /// Multiplier applied to the build-43 turn duration. 1 at the default setting.
    static var turnScale: Double { turnSeconds / defaultTurn }
    /// Multiplier applied to the build-43 travel timetable. 1 at the default setting.
    static var travelScale: Double { travelSeconds / defaultTravel }

    /// UFO half-hourly event; missing key means on (the default).
    static var ufoEnabled: Bool {
        if UserDefaults.standard.object(forKey: ufoKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: ufoKey)
    }

    static var isDefault: Bool {
        turnSeconds == defaultTurn && travelSeconds == defaultTravel && dwellSeconds == defaultDwell
    }

    static func reset() {
        UserDefaults.standard.set(defaultTurn, forKey: turnKey)
        UserDefaults.standard.set(defaultTravel, forKey: travelKey)
        UserDefaults.standard.set(defaultDwell, forKey: dwellKey)
    }

    private static func value(_ key: String, _ fallback: Double) -> Double {
        if let v = UserDefaults.standard.object(forKey: key) as? Double { return v }
        return fallback
    }

    private static func clamped(_ v: Double, _ r: ClosedRange<Double>) -> Double {
        min(max(v, r.lowerBound), r.upperBound)
    }
}

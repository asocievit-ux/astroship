import Foundation
import SwiftUI
import UIKit

/// Sleep timer. Settings stores a preferred duration (`durationMinutes`, persisted).
/// The top-bar moon.zzz button starts a countdown of that length: when it runs out
/// the music fades, the 3D view stops rendering, and the system idle timer is
/// re-enabled so the device can lock. A tap on the screen wakes everything up.
@MainActor
final class SleepTimer: ObservableObject {
    static let shared = SleepTimer()
    static let choices = [15, 30, 45, 60, 90, 120]   // minutes
    static let defaultMinutes = 30
    static let durationKey = "sleepTimerMinutes"

    /// Preferred duration for the top-bar sleep button. Changing it does not start a timer.
    @Published var durationMinutes: Int {
        didSet { UserDefaults.standard.set(durationMinutes, forKey: Self.durationKey) }
    }
    @Published private(set) var endDate: Date?
    @Published private(set) var asleep = false
    /// Minutes remaining on a running countdown (0 if none).
    var runningMinutes: Int {
        guard let end = endDate else { return 0 }
        return max(0, Int(end.timeIntervalSinceNow / 60))
    }

    /// Set by the app: pauses / resumes rendering.
    var onSleep: (() -> Void)?
    var onWake: (() -> Void)?

    private var timer: Timer?

    private init() {
        let saved = UserDefaults.standard.object(forKey: Self.durationKey) as? Int
        let v = saved ?? Self.defaultMinutes
        durationMinutes = Self.choices.contains(v) ? v : Self.defaultMinutes
    }

    /// Start (or restart) a timer. `m` defaults to the Settings duration.
    func start(minutes m: Int? = nil) {
        let mins = m ?? durationMinutes
        timer?.invalidate(); timer = nil
        guard mins > 0 else { endDate = nil; return }
        let end = Date().addingTimeInterval(TimeInterval(mins * 60))
        endDate = end
        timer = Timer.scheduledTimer(withTimeInterval: end.timeIntervalSinceNow, repeats: false) { _ in
            Task { @MainActor in SleepTimer.shared.fire() }
        }
    }

    /// Also called when the app returns to the foreground, in case the timer passed while suspended.
    func checkExpired() {
        if let end = endDate, Date() >= end { fire() }
    }

    private func fire() {
        timer?.invalidate(); timer = nil
        endDate = nil
        asleep = true
        AmbientMusic.shared.fadeOutAndStop(seconds: 8)
        onSleep?()
        UIApplication.shared.isIdleTimerDisabled = false   // let the device auto-lock
    }

    func wake() {
        guard asleep else { return }
        asleep = false
        onWake?()
        UIApplication.shared.isIdleTimerDisabled = true
        AmbientMusic.shared.start()
    }

    func remainingText(now: Date) -> String? {
        guard let end = endDate else { return nil }
        let s = max(0, Int(end.timeIntervalSince(now)))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

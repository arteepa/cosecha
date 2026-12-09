import AppKit
import Foundation

/// When Cosecha asks whether time away from the Mac should count. Like Harvest, the timer
/// keeps running through these events; once you're back a window offers to keep the time,
/// remove it and keep timing, or stop the timer at the moment it happened.
struct AutoStopSettings: Equatable {
    var onSleep = true
    var onScreenLock = false
    /// Covers quitting Cosecha, logging out, shutting down and restarting. With it on,
    /// a timer left running by a crash is stopped at its last heartbeat on next launch.
    var onQuit = true
    var atTimeEnabled = false
    /// Minutes after local midnight for the daily stop.
    var atMinuteOfDay = 18 * 60

    private enum Key {
        static let onSleep = "autoStop.onSleep"
        static let onScreenLock = "autoStop.onScreenLock"
        static let onQuit = "autoStop.onQuit"
        static let atTimeEnabled = "autoStop.atTimeEnabled"
        static let atMinuteOfDay = "autoStop.atMinuteOfDay"
    }

    init() {}

    init(defaults: UserDefaults) {
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        onSleep = bool(Key.onSleep, onSleep)
        onScreenLock = bool(Key.onScreenLock, onScreenLock)
        onQuit = bool(Key.onQuit, onQuit)
        atTimeEnabled = bool(Key.atTimeEnabled, atTimeEnabled)
        if defaults.object(forKey: Key.atMinuteOfDay) != nil {
            atMinuteOfDay = min(max(defaults.integer(forKey: Key.atMinuteOfDay), 0), 24 * 60 - 1)
        }
    }

    func save(to defaults: UserDefaults) {
        defaults.set(onSleep, forKey: Key.onSleep)
        defaults.set(onScreenLock, forKey: Key.onScreenLock)
        defaults.set(onQuit, forKey: Key.onQuit)
        defaults.set(atTimeEnabled, forKey: Key.atTimeEnabled)
        defaults.set(atMinuteOfDay, forKey: Key.atMinuteOfDay)
    }
}

/// System and app events the store reacts to; `SystemEventMonitor` turns
/// NSWorkspace / distributed notifications into these.
enum SystemEvent {
    case launched
    case willSleep
    case didWake
    case screenLocked
    case screenUnlocked
    case willPowerOff
    case willQuit
    /// Midnight passed or the system clock changed: "today" may be a different day.
    case dayChanged
}

/// Why Cosecha asks about a stretch of time while a timer ran.
enum InterruptionReason: String, Codable, Equatable {
    /// No keyboard or mouse input for the idle threshold.
    case idle
    case sleep
    case screenLock
    case shutdown
    case quit
    case unexpectedQuit
    /// The daily "ask me at" time passed.
    case scheduled
}

/// An event that happened while a timer ran, waiting for you to come back and decide.
/// Persisted so a quit or shutdown doesn't lose it.
struct PendingInterruption: Codable, Equatable {
    let entryId: Int64
    let reason: InterruptionReason
    let since: Date
}

/// What to do with the time since an interruption.
enum InterruptionChoice {
    /// Keep the time and keep timing.
    case keep
    /// Remove the time and keep timing.
    case remove
    /// Remove the time and stop the timer when it started.
    case stop
}

/// Forwards sleep, lock, unlock and power-off notifications to the store. Lives as long as the app.
@MainActor
final class SystemEventMonitor {
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    init(handler: @escaping @MainActor (SystemEvent) -> Void) {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed = DistributedNotificationCenter.default()
        let mapping: [(NotificationCenter, Notification.Name, SystemEvent)] = [
            (workspace, NSWorkspace.willSleepNotification, .willSleep),
            (workspace, NSWorkspace.didWakeNotification, .didWake),
            (workspace, NSWorkspace.willPowerOffNotification, .willPowerOff),
            (distributed, Notification.Name("com.apple.screenIsLocked"), .screenLocked),
            (distributed, Notification.Name("com.apple.screenIsUnlocked"), .screenUnlocked),
            (NotificationCenter.default, .NSCalendarDayChanged, .dayChanged),
            (NotificationCenter.default, .NSSystemClockDidChange, .dayChanged),
        ]
        for (center, name, event) in mapping {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { handler(event) }
            }
            tokens.append((center, token))
        }
    }
}

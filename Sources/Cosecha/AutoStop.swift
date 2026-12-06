import AppKit
import Foundation

/// When the running timer stops by itself. Modeled on Clockify's Mac auto-stop
/// (screen lock, sleep, power off) plus its browser extension's "stop at a set time".
/// Time is always cut at the moment of the event, so sleep or lock time is never counted.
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
    case willPowerOff
    case willQuit
    /// Midnight passed or the system clock changed: "today" may be a different day.
    case dayChanged
}

enum AutoStopReason: Equatable {
    case sleep
    case screenLock
    case shutdown
    case quit
    case unexpectedQuit
    case scheduled

    var explanation: String {
        switch self {
        case .sleep: "the Mac went to sleep"
        case .screenLock: "the screen locked"
        case .shutdown: "the Mac shut down or logged out"
        case .quit: "Cosecha quit"
        case .unexpectedQuit: "Cosecha closed unexpectedly"
        case .scheduled: "of the daily stop time"
        }
    }
}

/// Shown in the popover so an automatic stop never looks like a bug.
struct AutoStopNotice: Equatable {
    let entryId: Int64
    let reason: AutoStopReason
    let stoppedAt: Date
}

/// Forwards sleep, lock and power-off notifications to the store. Lives as long as the app.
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

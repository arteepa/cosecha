import AppKit
import Carbon.HIToolbox
import Observation

/// A global keyboard shortcut. `modifiers` holds `NSEvent.ModifierFlags` raw bits;
/// `key` is the label shown to the user (captured when the shortcut was recorded).
struct Shortcut: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt
    var key: String

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var carbonModifiers: UInt32 {
        var result: UInt32 = 0
        if flags.contains(.command) { result |= UInt32(cmdKey) }
        if flags.contains(.option) { result |= UInt32(optionKey) }
        if flags.contains(.control) { result |= UInt32(controlKey) }
        if flags.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }

    var displayString: String {
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        return text + key
    }

    static func keyLabel(keyCode: UInt16, characters: String?) -> String {
        let named: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        return named[Int(keyCode)] ?? (characters ?? "?").uppercased()
    }
}

enum ShortcutAction: String, CaseIterable, Identifiable {
    case togglePopover
    case startStopTimer
    case newEntry

    var id: String { rawValue }

    var hotKeyId: UInt32 {
        switch self {
        case .togglePopover: 1
        case .startStopTimer: 2
        case .newEntry: 3
        }
    }

    var title: String {
        switch self {
        case .togglePopover: "Show or hide Cosecha"
        case .startStopTimer: "Stop the timer, or restart the last entry"
        case .newEntry: "New time entry"
        }
    }

    var defaultShortcut: Shortcut {
        let mods = NSEvent.ModifierFlags([.control, .option, .command]).rawValue
        switch self {
        case .togglePopover: return Shortcut(keyCode: UInt32(kVK_ANSI_T), modifiers: mods, key: "T")
        case .startStopTimer: return Shortcut(keyCode: UInt32(kVK_ANSI_S), modifiers: mods, key: "S")
        case .newEntry: return Shortcut(keyCode: UInt32(kVK_ANSI_N), modifiers: mods, key: "N")
        }
    }
}

/// App preferences, persisted in UserDefaults. (Auto-stop settings live on `Store`.)
@MainActor
@Observable
final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults

    var idleDetectionEnabled: Bool {
        didSet { defaults.set(idleDetectionEnabled, forKey: Keys.idleEnabled) }
    }

    /// Minutes without keyboard or mouse input before time counts as idle.
    var idleThresholdMinutes: Int {
        didSet { defaults.set(idleThresholdMinutes, forKey: Keys.idleMinutes) }
    }

    // MARK: Billing

    /// ISO 4217 code used to show amounts in reports and CSV exports.
    var currencyCode: String {
        didSet { defaults.set(currencyCode, forKey: Keys.currency) }
    }

    /// Hourly rate for billable time when neither the task nor the project sets one.
    var defaultHourlyRate: Double? {
        didSet { defaults.set(defaultHourlyRate, forKey: Keys.defaultRate) }
    }

    // MARK: Backups

    var backupsEnabled: Bool {
        didSet { defaults.set(backupsEnabled, forKey: Keys.backupsEnabled) }
    }

    var backupLocation: BackupLocation {
        didSet { defaults.set(backupLocation.rawValue, forKey: Keys.backupLocation) }
    }

    var customBackupPath: String? {
        didSet { defaults.set(customBackupPath, forKey: Keys.backupPath) }
    }

    var backupsToKeep: Int {
        didSet { defaults.set(backupsToKeep, forKey: Keys.backupsToKeep) }
    }

    var lastBackupAt: Date? {
        didSet { defaults.set(lastBackupAt, forKey: Keys.lastBackup) }
    }

    // MARK: Shortcuts

    private(set) var shortcuts: [ShortcutAction: Shortcut] = [:]
    /// Shortcuts macOS refused to register (usually taken by another app). Not persisted.
    var unavailableShortcuts: Set<ShortcutAction> = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        idleDetectionEnabled = defaults.object(forKey: Keys.idleEnabled) as? Bool ?? true
        idleThresholdMinutes = max(1, defaults.object(forKey: Keys.idleMinutes) as? Int ?? 10)
        currencyCode = defaults.string(forKey: Keys.currency) ?? Locale.current.currency?.identifier ?? "USD"
        defaultHourlyRate = defaults.object(forKey: Keys.defaultRate) as? Double
        backupsEnabled = defaults.object(forKey: Keys.backupsEnabled) as? Bool ?? true
        backupLocation = defaults.string(forKey: Keys.backupLocation).flatMap(BackupLocation.init(rawValue:)) ?? .applicationSupport
        customBackupPath = defaults.string(forKey: Keys.backupPath)
        backupsToKeep = max(1, defaults.object(forKey: Keys.backupsToKeep) as? Int ?? 14)
        lastBackupAt = defaults.object(forKey: Keys.lastBackup) as? Date
        for action in ShortcutAction.allCases {
            shortcuts[action] = Self.loadShortcut(for: action, from: defaults)
        }
    }

    func shortcut(for action: ShortcutAction) -> Shortcut? { shortcuts[action] }

    /// `nil` clears the shortcut; it stays cleared rather than falling back to the default.
    func setShortcut(_ shortcut: Shortcut?, for action: ShortcutAction) {
        shortcuts[action] = shortcut
        let key = Keys.shortcut(action)
        if let shortcut, let data = try? JSONEncoder().encode(shortcut) {
            defaults.set(data, forKey: key)
        } else {
            defaults.set(Keys.cleared, forKey: key)
        }
    }

    func restoreDefaultShortcuts() {
        for action in ShortcutAction.allCases {
            defaults.removeObject(forKey: Keys.shortcut(action))
            shortcuts[action] = action.defaultShortcut
        }
    }

    private static func loadShortcut(for action: ShortcutAction, from defaults: UserDefaults) -> Shortcut? {
        let key = Keys.shortcut(action)
        if let data = defaults.data(forKey: key), let shortcut = try? JSONDecoder().decode(Shortcut.self, from: data) {
            return shortcut
        }
        if defaults.string(forKey: key) == Keys.cleared { return nil }
        return action.defaultShortcut
    }

    private enum Keys {
        static let idleEnabled = "idleDetectionEnabled"
        static let idleMinutes = "idleThresholdMinutes"
        static let cleared = "none"
        static let currency = "currencyCode"
        static let defaultRate = "defaultHourlyRate"
        static let backupsEnabled = "backupsEnabled"
        static let backupLocation = "backupLocation"
        static let backupPath = "customBackupPath"
        static let backupsToKeep = "backupsToKeep"
        static let lastBackup = "lastBackupAt"
        static func shortcut(_ action: ShortcutAction) -> String { "shortcut.\(action.rawValue)" }
    }
}

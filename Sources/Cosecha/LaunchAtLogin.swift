import Foundation
import Observation
import ServiceManagement

/// Opens Cosecha when you log in, through macOS Login Items (`SMAppService.mainApp`).
/// macOS owns the setting (it also shows up in System Settings → General → Login Items),
/// so the state is always read back from the system instead of being stored here.
@MainActor
@Observable
final class LaunchAtLogin {
    static let shared = LaunchAtLogin()

    private(set) var status: SMAppService.Status = .notRegistered
    private(set) var lastError: String?

    private static let defaultAppliedKey = "launchAtLoginDefaultApplied"

    private init() {
        refresh()
    }

    var isEnabled: Bool { status == .enabled }
    var needsApproval: Bool { status == .requiresApproval }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    func setEnabled(_ enabled: Bool) {
        lastError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            lastError = error.localizedDescription
            NSLog("Cosecha: launch at login \(enabled ? "register" : "unregister") failed: \(error)")
        }
        refresh()
    }

    /// Turns launch at login on the first time Cosecha runs as an app bundle, like most
    /// menu bar trackers do. After that it only follows what the user picks.
    func applyDefaultOnFirstLaunch(defaults: UserDefaults = .standard) {
        guard Bundle.main.bundleURL.pathExtension == "app",
              !defaults.bool(forKey: Self.defaultAppliedKey) else { return }
        defaults.set(true, forKey: Self.defaultAppliedKey)
        // A never-registered app can report .notFound as well as .notRegistered.
        if !isEnabled && !needsApproval {
            setEnabled(true)
        }
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

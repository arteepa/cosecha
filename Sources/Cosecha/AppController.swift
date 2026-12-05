import AppKit
import Observation

/// Something the popover should do the next time it shows (e.g. from a global shortcut).
@MainActor
@Observable
final class PopoverRequests {
    var pendingMode: PopoverView.Mode?
}

/// App-wide wiring that isn't view state: global shortcuts and idle detection.
@MainActor
final class AppController {
    static let shared = AppController()

    let store = AppState.store
    let settings = AppState.settings
    let requests = AppState.requests
    private let idlePrompt = IdlePromptPresenter()
    private var idleMonitor: IdleMonitor?

    func start() {
        applyShortcuts()
        let monitor = IdleMonitor(store: store, settings: settings, isBusy: { [weak self] in
            self?.idlePrompt.isVisible ?? false
        }, onIdle: { [weak self] event in
            guard let self else { return }
            idlePrompt.show(event, store: store)
        })
        monitor.start()
        idleMonitor = monitor
    }

    func setShortcut(_ shortcut: Shortcut?, for action: ShortcutAction) {
        settings.setShortcut(shortcut, for: action)
        register(action)
    }

    func restoreDefaultShortcuts() {
        settings.restoreDefaultShortcuts()
        applyShortcuts()
    }

    private func applyShortcuts() {
        ShortcutAction.allCases.forEach(register)
    }

    private func register(_ action: ShortcutAction) {
        let ok = HotKeyCenter.shared.register(id: action.hotKeyId, shortcut: settings.shortcut(for: action)) { [weak self] in
            self?.perform(action)
        }
        if ok { settings.unavailableShortcuts.remove(action) } else { settings.unavailableShortcuts.insert(action) }
    }

    func perform(_ action: ShortcutAction) {
        switch action {
        case .togglePopover:
            StatusItemBridge.togglePopover()
        case .startStopTimer:
            store.toggleLastTimer()
        case .newEntry:
            requests.pendingMode = .new
            StatusItemBridge.showPopover()
        }
    }
}

/// SwiftUI's MenuBarExtra has no API to open its window, so shortcuts click its status item.
@MainActor
enum StatusItemBridge {
    private static func statusButton() -> NSStatusBarButton? {
        for window in NSApp.windows where String(describing: type(of: window)).contains("StatusBarWindow") {
            if let button = findButton(in: window.contentView) { return button }
        }
        return nil
    }

    private static func findButton(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let button = view as? NSStatusBarButton { return button }
        for subview in view.subviews {
            if let button = findButton(in: subview) { return button }
        }
        return nil
    }

    static var isPopoverShown: Bool {
        NSApp.windows.contains { $0.isVisible && String(describing: type(of: $0)).contains("MenuBarExtraWindow") }
    }

    static func togglePopover() {
        statusButton()?.performClick(nil)
    }

    static func showPopover() {
        if !isPopoverShown { togglePopover() }
    }
}

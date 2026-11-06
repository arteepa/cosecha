import AppKit
import SwiftUI

@main
struct CosechaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let store = AppState.store

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(store)
        } label: {
            MenuBarLabel(store: store)
        }
        .menuBarExtraStyle(.window)

        Window("Cosecha", id: ManageView.windowId) {
            ManageView()
                .environment(store)
        }
        .defaultSize(width: 620, height: 480)
        .windowResizability(.contentMinSize)
    }
}

@MainActor
enum AppState {
    static let store = Store.makeDefault()
}

struct MenuBarLabel: View {
    let store: Store

    var body: some View {
        if let running = store.running {
            HStack(spacing: 3) {
                Image(systemName: "timer")
                Text(DurationText.format(running.total(at: store.now)))
                    .monospacedDigit()
            }
        } else {
            Image(systemName: "clock")
        }
    }
}

extension NSApplication {
    /// Menu bar apps have no Dock icon, so windows they open need an explicit nudge forward.
    func bringToFront() {
        activate(ignoringOtherApps: true)
    }
}

import AppKit
import SwiftUI

/// Dev aid: `Cosecha --snapshot <dir>` renders the main screens to PNGs and exits.
/// Pair with `COSECHA_DB=<scratch.sqlite>` to keep real data out of it.
enum Snapshots {
    static var outputDirectory: URL? {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--snapshot"), args.indices.contains(index + 1) else { return nil }
        return URL(fileURLWithPath: args[index + 1], isDirectory: true)
    }

    @MainActor
    static func render(store: Store, to directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let editId = store.entries.first?.id
        func env<V: View>(_ view: V) -> AnyView {
            AnyView(view.environment(store).environment(AppState.settings).environment(AppState.requests)
                .environment(AppState.backups).environment(AppState.manage))
        }
        let shots: [(String, AnyView)] = [
            ("popover", env(PopoverView())),
            ("popover-new", env(PopoverView(initialMode: .new))),
            ("popover-edit", env(PopoverView(initialMode: editId.map { .edit($0) } ?? .list))),
        ]
        for (name, view) in shots {
            write(view, to: directory.appendingPathComponent("\(name).png"))
        }
        let previousSection = AppState.manage.section
        for section in ManageSection.allCases {
            AppState.manage.section = section
            write(env(ManageView().frame(width: 820, height: 560)), to: directory.appendingPathComponent("manage-\(section.rawValue).png"))
        }
        AppState.manage.section = previousSection
        write(env(ReportsView(period: .thisWeek).frame(width: 1000, height: 640)), to: directory.appendingPathComponent("reports.png"))
        write(env(ProjectPicker(selection: .constant(store.entries.first?.projectId), startSearching: true).padding().frame(width: 320)),
              to: directory.appendingPathComponent("project-picker.png"))
        let summaryKey = "showTimeSummary"
        let previousSummary = UserDefaults.standard.object(forKey: summaryKey)
        UserDefaults.standard.set(true, forKey: summaryKey)
        write(env(PopoverView()), to: directory.appendingPathComponent("popover-summary.png"))
        UserDefaults.standard.set(previousSummary, forKey: summaryKey)
        if let running = store.running {
            let end = Date()
            let event = IdleEvent(entryId: running.id, idleStart: end.addingTimeInterval(-25 * 60), idleEnd: end)
            write(env(IdlePromptView(event: event) {}), to: directory.appendingPathComponent("idle-prompt.png"))
        }
        if let running = store.running {
            let end = Date()
            for (name, reason, minutes) in [("sleep", InterruptionReason.sleep, 72.0), ("scheduled", .scheduled, 3)] {
                let event = IdleEvent(entryId: running.id, idleStart: end.addingTimeInterval(-minutes * 60), idleEnd: end, reason: reason)
                write(env(IdlePromptView(event: event) {}), to: directory.appendingPathComponent("interruption-\(name).png"))
            }
        }
        for (name, appearance) in [("menubar-light", NSAppearance.Name.aqua), ("menubar-dark", .darkAqua)] {
            let label = AnyView(MenuBarLabel(store: store).padding(.horizontal, 8).frame(height: 24))
            write(label, to: directory.appendingPathComponent("\(name).png"), appearance: NSAppearance(named: appearance))
        }
    }

    @MainActor
    private static func write(_ view: AnyView, to url: URL, appearance: NSAppearance? = nil) {
        let hosting = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        hosting.appearance = appearance
        let size = hosting.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else { return }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var systemEvents: SystemEventMonitor?

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            if let directory = Snapshots.outputDirectory {
                Snapshots.render(store: AppState.store, to: directory)
                NSApp.terminate(nil)
                return
            }
            let store = AppState.store
            // Before `.launched`, so a quit or crash found at launch can open its window.
            AppController.shared.start()
            systemEvents = SystemEventMonitor { store.handle($0) }
            store.handle(.launched)
            LaunchAtLogin.shared.applyDefaultOnFirstLaunch()
            AppState.backups.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard Snapshots.outputDirectory == nil else { return }
        MainActor.assumeIsolated { AppState.store.handle(.willQuit) }
    }
}

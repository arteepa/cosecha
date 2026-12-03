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
        let shots: [(String, AnyView)] = [
            ("popover", AnyView(PopoverView().environment(store))),
            ("popover-new", AnyView(PopoverView(initialMode: .new).environment(store))),
            ("popover-edit", AnyView(PopoverView(initialMode: editId.map { .edit($0) } ?? .list).environment(store))),
            ("manage", AnyView(ManageView().environment(store).frame(width: 620, height: 420))),
        ]
        for (name, view) in shots {
            write(view, to: directory.appendingPathComponent("\(name).png"))
        }
        write(AnyView(TimerTab().environment(store).padding().frame(width: 560)),
              to: directory.appendingPathComponent("settings-timer.png"))
        if let entry = store.entries.first(where: { !$0.isRunning }), store.autoStopNotice == nil {
            store.autoStopNotice = AutoStopNotice(entryId: entry.id, reason: .sleep, stoppedAt: Date())
            write(AnyView(PopoverView().environment(store)), to: directory.appendingPathComponent("popover-autostop.png"))
            store.autoStopNotice = nil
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
            systemEvents = SystemEventMonitor { store.handle($0) }
            store.handle(.launched)
            LaunchAtLogin.shared.applyDefaultOnFirstLaunch()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard Snapshots.outputDirectory == nil else { return }
        MainActor.assumeIsolated { AppState.store.handle(.willQuit) }
    }
}

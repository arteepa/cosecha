import AppKit
import CoreGraphics
import SwiftUI

/// A stretch of idle time while a timer ran, reported once the user is back.
struct IdleEvent: Equatable, Identifiable {
    let entryId: Int64
    let idleStart: Date
    let idleEnd: Date

    var id: Date { idleStart }
    var duration: TimeInterval { idleEnd.timeIntervalSince(idleStart) }
}

/// Pure idle bookkeeping, fed by `IdleMonitor` every few seconds. Idle starts at the last
/// keyboard/mouse input (or at sleep, when sleep doesn't stop the timer) and ends at the
/// first input after it. Only stretches of at least `threshold` produce an event, and
/// only if the same timer is still running from before the idle time began.
struct IdleTracker {
    var threshold: TimeInterval
    private(set) var idleSince: Date?
    private(set) var entryId: Int64?

    init(threshold: TimeInterval) { self.threshold = threshold }

    mutating func noteSleep(at date: Date, running: TimeEntry?) {
        guard let running, let started = running.timerStartedAt else { return }
        if idleSince == nil || entryId != running.id {
            idleSince = max(started, date)
            entryId = running.id
        }
    }

    mutating func update(idleSeconds: TimeInterval, now: Date, running: TimeEntry?) -> IdleEvent? {
        guard let running, let started = running.timerStartedAt else {
            reset()
            return nil
        }
        if idleSeconds >= threshold {
            if idleSince == nil || entryId != running.id {
                idleSince = max(started, now.addingTimeInterval(-idleSeconds))
                entryId = running.id
            }
            return nil
        }
        defer { reset() }
        guard let since = idleSince, entryId == running.id, started <= since else { return nil }
        let end = now.addingTimeInterval(-idleSeconds)
        guard end.timeIntervalSince(since) >= threshold else { return nil }
        return IdleEvent(entryId: running.id, idleStart: since, idleEnd: end)
    }

    mutating func reset() {
        idleSince = nil
        entryId = nil
    }
}

/// Polls the system's input idle time and turns long idle stretches into `IdleEvent`s.
@MainActor
final class IdleMonitor {
    private let store: Store
    private let settings: AppSettings
    private let onIdle: (IdleEvent) -> Void
    private let isBusy: () -> Bool
    private var tracker = IdleTracker(threshold: 600)
    private var timer: Timer?
    private var tokens: [NSObjectProtocol] = []

    init(store: Store, settings: AppSettings, isBusy: @escaping () -> Bool, onIdle: @escaping (IdleEvent) -> Void) {
        self.store = store
        self.settings = settings
        self.isBusy = isBusy
        self.onIdle = onIdle
    }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.noteSleep() }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            })
        }
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Sleep that auto-stop doesn't handle counts as idle time from the moment it starts.
    private func noteSleep() {
        guard settings.idleDetectionEnabled else { return }
        tracker.noteSleep(at: Date(), running: store.running)
    }

    private func tick() {
        guard settings.idleDetectionEnabled else {
            tracker.reset()
            return
        }
        guard !isBusy() else { return }
        tracker.threshold = TimeInterval(settings.idleThresholdMinutes * 60)
        if let event = tracker.update(idleSeconds: Self.systemIdleSeconds(), now: Date(), running: store.running) {
            onIdle(event)
        }
    }

    /// Seconds since the last keyboard, mouse or trackpad event, system-wide. Needs no permission.
    static func systemIdleSeconds() -> TimeInterval {
        guard let anyInput = CGEventType(rawValue: UInt32.max) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}

/// Shows the "you were idle" choices in a small floating window, even when the popover is closed.
@MainActor
final class IdlePromptPresenter {
    private var panel: NSPanel?

    var isVisible: Bool { panel?.isVisible == true }

    func show(_ event: IdleEvent, store: Store) {
        close()
        let view = IdlePromptView(event: event) { [weak self] in self?.close() }
            .environment(store)
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = .preferredContentSize
        let panel = NSPanel(contentViewController: controller)
        panel.styleMask = [.titled, .closable]
        panel.title = "Cosecha"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.center()
        self.panel = panel
        NSApp.bringToFront()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        panel?.close()
        panel = nil
    }
}

struct IdlePromptView: View {
    @Environment(Store.self) private var store
    let event: IdleEvent
    let onDone: () -> Void

    @State private var addingEntry = false
    @State private var projectId: Int64?
    @State private var taskId: Int64?
    @State private var notes = ""
    @State private var pickerSearching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text("You were idle for \(DurationText.spoken(event.duration)) while tracking time")
                        .font(.headline)
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if addingEntry {
                newEntryForm
            } else {
                VStack(spacing: 6) {
                    choice("Continue timing and keep idle time", prominent: false) { onDone() }
                    choice("Continue timing and remove idle time", prominent: true) {
                        store.removeIdleTime(event, stop: false)
                        onDone()
                    }
                    choice("Stop timer and remove idle time", prominent: false) {
                        store.removeIdleTime(event, stop: true)
                        onDone()
                    }
                    choice("Add idle time as a new entry…", prominent: false) {
                        projectId = store.lastUsedProjectId.flatMap { store.project($0)?.archived == false ? $0 : nil }
                            ?? store.activeProjects.first?.id
                        addingEntry = true
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private var detail: String {
        let range = "\(event.idleStart.formatted(date: .omitted, time: .shortened)) – \(event.idleEnd.formatted(date: .omitted, time: .shortened))"
        guard let entry = store.entry(id: event.entryId), let project = store.project(entry.projectId) else {
            return "From \(range)."
        }
        let task = store.task(entry.taskId).map { " · \($0.name)" } ?? ""
        return "From \(range), on \(project.name)\(task)."
    }

    private func choice(_ title: String, prominent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .controlSize(.large)
        .buttonStyle(prominent ? AnyPrimitiveButtonStyle(.borderedProminent) : AnyPrimitiveButtonStyle(.bordered))
    }

    private var newEntryForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The idle time is removed from the running timer and saved as its own entry.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Project").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    ProjectPicker(selection: $projectId)
                }
                GridRow {
                    Text("Task").foregroundStyle(.secondary)
                    TaskPicker(selection: $taskId)
                }
                GridRow {
                    Text("Notes").foregroundStyle(.secondary)
                    TextField("Optional", text: $notes).textFieldStyle(.roundedBorder)
                }
            }
            .onPreferenceChange(PickerSearchingKey.self) { pickerSearching = $0 }
            HStack {
                Spacer()
                Button("Back") { addingEntry = false }
                    .keyboardShortcut(pickerSearching ? nil : .cancelAction)
                Button("Add entry") {
                    if let projectId {
                        store.moveIdleTimeToNewEntry(event, projectId: projectId, taskId: taskId, notes: notes)
                    }
                    onDone()
                }
                .keyboardShortcut(pickerSearching ? nil : .defaultAction)
                .disabled(projectId == nil)
            }
        }
    }
}

/// Type-erased button style so a conditional style doesn't need two view branches.
struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView

    init<S: PrimitiveButtonStyle>(_ style: S) {
        make = { AnyView(style.makeBody(configuration: $0)) }
    }

    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

import AppKit
import CoreGraphics
import SwiftUI

/// A stretch of time away while a timer ran, reported once the user is back. For `.idle`
/// it ends at the first input after idling; for other reasons the end is only provisional
/// (the moment the window opened) and the time is cut up to your choice in it.
struct IdleEvent: Equatable, Identifiable {
    let entryId: Int64
    let idleStart: Date
    let idleEnd: Date
    var reason: InterruptionReason = .idle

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

    /// When the last input happened, if it's been at least the idle threshold.
    var idleSince: Date? {
        guard settings.idleDetectionEnabled else { return nil }
        let idle = Self.systemIdleSeconds()
        guard idle >= TimeInterval(settings.idleThresholdMinutes * 60) else { return nil }
        return Date().addingTimeInterval(-idle)
    }

    /// Sleep that Cosecha isn't set to ask about counts as idle time from the moment it starts.
    private func noteSleep() {
        guard settings.idleDetectionEnabled else { return }
        tracker.noteSleep(at: Date(), running: store.running)
    }

    private func tick() {
        guard settings.idleDetectionEnabled else {
            tracker.reset()
            return
        }
        guard !isBusy() else {
            tracker.reset()
            return
        }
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

/// Shows the "while you were away" choices in a small floating window, even when the
/// popover is closed. Closing it without choosing keeps the time.
@MainActor
final class IdlePromptPresenter: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var shown: (event: IdleEvent, store: Store)?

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
        panel.delegate = self
        panel.center()
        self.panel = panel
        shown = (event, store)
        NSApp.bringToFront()
        panel.makeKeyAndOrderFront(nil)
    }

    /// Closes after a choice was made (the choice already settled the interruption).
    func close() {
        shown = nil
        panel?.close()
        panel = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let shown else { return }
        self.shown = nil
        panel = nil
        shown.store.resolveInterruption(shown.event, .keep)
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

    private var isIdle: Bool { event.reason == .idle }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 28))
                    .foregroundStyle(.orange)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline)
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if addingEntry {
                newEntryForm
            } else if isIdle {
                VStack(spacing: 6) {
                    choice("Continue timing and keep idle time", prominent: false) { resolve(.keep) }
                    choice("Continue timing and remove idle time", prominent: true) { resolve(.remove) }
                    choice("Stop timer and remove idle time", prominent: false) { resolve(.stop) }
                    choice("Add idle time as a new entry…", prominent: false) {
                        projectId = store.lastUsedProjectId.flatMap { store.project($0)?.archived == false ? $0 : nil }
                            ?? store.activeProjects.first?.id
                        addingEntry = true
                    }
                }
            } else {
                VStack(spacing: 6) {
                    choice("Keep the time and continue timing", prominent: false) { resolve(.keep) }
                    choice("Remove the time and continue timing", prominent: true) { resolve(.remove) }
                        .keyboardShortcut(.defaultAction)
                    choice("Remove the time and stop the timer at \(since)", prominent: false) { resolve(.stop) }
                }
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func resolve(_ choice: InterruptionChoice) {
        store.resolveInterruption(event, choice)
        onDone()
    }

    private var symbol: String {
        switch event.reason {
        case .idle: "moon.zzz.fill"
        case .sleep: "powersleep"
        case .screenLock: "lock.fill"
        case .shutdown, .quit: "power"
        case .unexpectedQuit: "exclamationmark.triangle.fill"
        case .scheduled: "clock.badge.exclamationmark"
        }
    }

    private var title: String {
        switch event.reason {
        case .idle: "You were idle for \(DurationText.spoken(event.duration)) while tracking time"
        case .sleep: "The Mac went to sleep while tracking time"
        case .screenLock: "The screen locked while tracking time"
        case .shutdown: "The Mac shut down while tracking time"
        case .quit: "Cosecha quit while tracking time"
        case .unexpectedQuit: "Cosecha closed unexpectedly while tracking time"
        case .scheduled: "It's past your daily stop time"
        }
    }

    /// The start time, with the day when it wasn't today.
    private var since: String {
        let time = event.idleStart.formatted(date: .omitted, time: .shortened)
        if store.calendar.isDate(event.idleStart, inSameDayAs: store.now) { return time }
        if store.calendar.isDateInYesterday(event.idleStart) { return "yesterday \(time)" }
        return event.idleStart.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + " \(time)"
    }

    private var onWhat: String {
        guard let entry = store.entry(id: event.entryId), let project = store.project(entry.projectId) else { return "" }
        let task = store.task(entry.taskId).map { " · \($0.name)" } ?? ""
        return ", on \(project.name)\(task)"
    }

    private var detail: String {
        if isIdle {
            let range = "\(event.idleStart.formatted(date: .omitted, time: .shortened)) – \(event.idleEnd.formatted(date: .omitted, time: .shortened))"
            return "From \(range)\(onWhat)."
        }
        let elapsed = max(store.now, event.idleEnd).timeIntervalSince(event.idleStart)
        return "The timer kept running since \(since) (\(DurationText.spoken(elapsed)))\(onWhat)."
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

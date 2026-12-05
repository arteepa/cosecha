import AppKit
import SwiftUI

struct PopoverView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(PopoverRequests.self) private var requests
    @Environment(AppSettings.self) private var settings
    @State private var mode: Mode
    @State private var contentHeight: CGFloat = 0
    @AppStorage("showTimeSummary") private var showingSummary = false

    init(initialMode: Mode = .list) {
        _mode = State(initialValue: initialMode)
    }

    enum Mode: Equatable {
        case list
        case new
        case edit(Int64)
    }

    var body: some View {
        VStack(spacing: 0) {
            DayHeader()
            WeekBar()
            Divider()
            content
            if let notice = store.autoStopNotice {
                Divider()
                AutoStopBanner(notice: notice)
            }
            if let error = store.lastError {
                Divider()
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    Text(error).font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Dismiss") { store.lastError = nil }.buttonStyle(.link).font(.caption)
                }
                .padding(10)
            }
            if showingSummary {
                Divider()
                SummaryPanel()
            }
            Divider()
            footer
        }
        .frame(width: 380)
        // When the height changes (e.g. switching days) the window should keep its top edge
        // under the menu bar and only move its bottom. Pin the content to the top and let
        // TopAnchoredWindow size the window to it.
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(TopAnchoredWindow(contentHeight: contentHeight))
        .onAppear {
            store.popoverOpened()
            takePendingMode()
        }
        .onChange(of: requests.pendingMode) { takePendingMode() }
        .onChange(of: store.selectedDay) {
            if case .edit = mode { mode = .list }
        }
    }

    private func takePendingMode() {
        guard let pending = requests.pendingMode else { return }
        requests.pendingMode = nil
        if pending == .new && !store.isSelectedDayToday { store.goToToday() }
        mode = pending
    }

    @ViewBuilder
    private var content: some View {
        switch mode {
        case .list:
            if store.activeProjects.isEmpty && store.entries.isEmpty {
                FirstProjectView()
            } else {
                entryList
            }
        case .new:
            EntryForm(entry: nil, store: store) { mode = .list }
        case .edit(let id):
            if let entry = store.entries.first(where: { $0.id == id }) {
                EntryForm(entry: entry, store: store) { mode = .list }
            } else {
                entryList
            }
        }
    }

    private var entryList: some View {
        VStack(spacing: 0) {
            if !store.visibleFavorites.isEmpty {
                FavoritesBar()
                Divider()
            }
            if store.entries.isEmpty {
                Text(store.isSelectedDayToday ? "Nothing tracked yet today." : "Nothing tracked on this day.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
            } else if store.entries.count > 6 {
                ScrollView { rows }.frame(height: 360)
            } else {
                rows
            }
            Divider()
            Button {
                mode = .new
            } label: {
                Label(store.isSelectedDayToday ? "New entry" : "Add time", systemImage: "plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut("n")
            .disabled(store.activeProjects.isEmpty)
            .padding(10)
        }
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(store.entries) { entry in
                EntryRow(entry: entry) { mode = .edit(entry.id) }
                if entry.id != store.entries.last?.id { Divider().padding(.leading, 31) }
            }
        }
    }

    private var footer: some View {
        HStack {
            Button("Manage…") {
                openWindow(id: ManageView.windowId)
                NSApp.bringToFront()
            }
            .keyboardShortcut(",")
            .help("Projects, tasks, clients, billing and settings (⌘,)")
            Button("Reports") {
                openWindow(id: ReportsView.windowId)
                NSApp.bringToFront()
            }
            .keyboardShortcut("r")
            Spacer()
            Button {
                showingSummary.toggle()
            } label: {
                HStack(spacing: 4) {
                    Text("Week \(DurationText.format(store.weekTotal))")
                        .font(.callout.monospacedDigit())
                    let amount = store.weekAmount(defaultRate: settings.defaultHourlyRate)
                    if amount > 0 {
                        Text("· \(MoneyText.format(amount, currency: settings.currencyCode, wholeUnits: true))")
                            .font(.callout.monospacedDigit())
                    }
                    Image(systemName: showingSummary ? "chevron.down" : "chevron.up")
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
            }
            .help(showingSummary ? "Hide time summary" : "Show today, yesterday, this week and this month")
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

/// Explains an automatic stop so it never looks like the timer misbehaved.
struct AutoStopBanner: View {
    @Environment(Store.self) private var store
    let notice: AutoStopNotice

    var body: some View {
        let entry = store.entries.first { $0.id == notice.entryId }
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Timer stopped at \(notice.stoppedAt.formatted(date: .omitted, time: .shortened)) because \(notice.reason.explanation).")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    if let entry, !entry.isRunning {
                        Button("Resume") { store.resume(entry) }
                    }
                    Button("Dismiss") { store.autoStopNotice = nil }
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
    }
}

struct DayHeader: View {
    @Environment(Store.self) private var store
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 6) {
            Button { store.shiftDay(by: -1) } label: { Image(systemName: "chevron.left") }
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Button { store.shiftDay(by: 1) } label: { Image(systemName: "chevron.right") }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            VStack(alignment: .leading, spacing: 1) {
                Text(store.selectedDay.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                    .font(.headline)
                if store.isSelectedDayToday {
                    Text("Today").font(.caption).foregroundStyle(.secondary)
                } else {
                    Button("Back to today") { store.goToToday() }
                        .buttonStyle(.link)
                        .font(.caption)
                        .keyboardShortcut("t")
                }
            }
            .padding(.leading, 4)
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(DurationText.format(store.dayTotal))
                    .font(.title2.monospacedDigit())
                    .fontWeight(.semibold)
                let amount = store.dayAmount(defaultRate: settings.defaultHourlyRate)
                if amount > 0 {
                    Text(MoneyText.format(amount, currency: settings.currencyCode, wholeUnits: true))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help(MoneyText.format(amount, currency: settings.currencyCode) + " billable on this day")
                }
            }
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

struct EntryRow: View {
    @Environment(Store.self) private var store
    let entry: TimeEntry
    let onEdit: () -> Void
    @State private var confirmingDelete = false

    var body: some View {
        if confirmingDelete {
            DeleteConfirmation(onDelete: { store.delete(entry) }, onCancel: { confirmingDelete = false })
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        } else {
            row
        }
    }

    @ViewBuilder private var row: some View {
        let project = store.project(entry.projectId)
        let client = store.client(project?.clientId)
        let task = store.task(entry.taskId)

        HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(Color(hex: project?.colorHex ?? "#888888"))
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(project?.name ?? "Unknown project").fontWeight(.semibold)
                    if let client { Text("(\(client.name))").foregroundStyle(.secondary) }
                }
                .lineLimit(1)
                if let task { Text(task.name).font(.callout) }
                if !entry.notes.isEmpty {
                    Text(entry.notes).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                if let range = timeRange {
                    Text(range).font(.caption).foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 8)
            Text(DurationText.format(entry.total(at: store.now)))
                .font(.system(.title3, design: .rounded).monospacedDigit())
                .fontWeight(entry.isRunning ? .bold : .regular)
            Button {
                entry.isRunning ? store.stop(entry) : store.resume(entry)
            } label: {
                Image(systemName: entry.isRunning ? "stop.fill" : "play.fill")
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.bordered)
            .tint(entry.isRunning ? .orange : nil)
            .help(entry.isRunning ? "Stop timer" : "Start timer")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(entry.isRunning ? Color.orange.opacity(0.12) : .clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
        .contextMenu {
            Button("Edit…", action: onEdit)
            Button(entry.isRunning ? "Stop timer" : "Start timer") {
                entry.isRunning ? store.stop(entry) : store.resume(entry)
            }
            Button(store.isFavorite(projectId: entry.projectId, taskId: entry.taskId) ? "Remove from Favorites" : "Add to Favorites") {
                store.toggleFavorite(projectId: entry.projectId, taskId: entry.taskId)
            }
            Divider()
            Button("Delete…", role: .destructive) { confirmingDelete = true }
        }
    }
}

extension EntryRow {
    /// "9:00 AM – 10:30 AM", or "9:00 AM – now" while running.
    fileprivate var timeRange: String? {
        guard let start = entry.startedAt else { return nil }
        let end = entry.isRunning ? "now" : entry.endedAt.map(ClockTime.format)
        return end.map { "\(ClockTime.format(start)) – \($0)" } ?? "From \(ClockTime.format(start))"
    }
}

/// Inline "are you sure" used before deleting an entry.
struct DeleteConfirmation: View {
    let onDelete: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "trash").foregroundStyle(.red)
            Text("Delete this time entry? This can't be undone.")
                .font(.callout)
            Spacer(minLength: 8)
            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button("Delete", role: .destructive, action: onDelete)
                .buttonStyle(.borderedProminent)
                .tint(.red)
        }
    }
}

struct FirstProjectView: View {
    @Environment(Store.self) private var store
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Add your first project to start tracking time.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("Project name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(name.trimmed.isEmpty)
            }
        }
        .padding(14)
    }

    private func add() {
        store.addProject(name: name, clientId: nil)
        name = ""
    }
}

/// Fits the hosting window to the content's height, keeping its top edge still so only the
/// bottom moves. MenuBarExtra grows its window from the top on its own, but shrank it around
/// its center, pulling it away from the menu bar; with the content able to fill a taller
/// window it no longer shrinks it at all, so this does the shrinking (and growing) instead.
struct TopAnchoredWindow: NSViewRepresentable {
    let contentHeight: CGFloat

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ nsView: AnchorView, context: Context) {
        nsView.contentHeight = contentHeight
    }

    final class AnchorView: NSView {
        private var observer: NSObjectProtocol?

        var contentHeight: CGFloat = 0 {
            didSet { if contentHeight != oldValue { fit() } }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard let window else { return }
            // The height may have changed while the window was closed: fit it when it shows.
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.fit() }
            }
            fit()
        }

        private func fit() {
            guard let window, window.isVisible, contentHeight > 0 else { return }
            let frame = window.frame
            let height = window.frameRect(forContentRect: NSRect(origin: .zero, size: NSSize(width: frame.width, height: contentHeight))).height
            DebugLog.log("fit content \(contentHeight) window \(frame) -> height \(height)") // DEBUGLOG
            guard abs(frame.height - height) > 0.5 else { return }
            window.setFrame(NSRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height), display: true)
        }
    }
}

// DEBUGLOG — temporary
import os
enum DebugLog {
    static let logger = Logger(subsystem: "local.cosecha.debug", category: "window")
    static func log(_ message: String) { logger.notice("\(message, privacy: .public)") }
}

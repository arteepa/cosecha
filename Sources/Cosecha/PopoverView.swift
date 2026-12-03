import AppKit
import SwiftUI

struct PopoverView: View {
    @Environment(Store.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var mode: Mode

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
            Divider()
            footer
        }
        .frame(width: 380)
        .onAppear { store.popoverOpened() }
        .onChange(of: store.selectedDay) {
            if case .edit = mode { mode = .list }
        }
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
            Spacer()
            Text("Week \(DurationText.format(store.weekTotal))")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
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
            Text(DurationText.format(store.dayTotal))
                .font(.title2.monospacedDigit())
                .fontWeight(.semibold)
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

    var body: some View {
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
            Divider()
            Button("Delete", role: .destructive) { store.delete(entry) }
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

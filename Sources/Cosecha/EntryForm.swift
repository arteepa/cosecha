import SwiftUI

/// Create or edit a time entry. Project is required; task and notes are optional.
/// For new entries today, leaving the duration empty starts a timer.
struct EntryForm: View {
    @Environment(Store.self) private var store
    let entry: TimeEntry?
    let onDone: () -> Void

    @State private var projectId: Int64?
    @State private var taskId: Int64?
    @State private var notes: String
    @State private var durationText: String
    @State private var error: String?
    private let initialDuration: String
    @FocusState private var focus: Field?

    private enum Field { case notes, duration }

    init(entry: TimeEntry?, store: Store, onDone: @escaping () -> Void) {
        self.entry = entry
        self.onDone = onDone
        let defaultProject = store.project(store.lastUsedProjectId).flatMap { $0.archived ? nil : $0.id }
        let duration = entry.map { DurationText.format($0.total(at: store.now)) } ?? ""
        _projectId = State(initialValue: entry?.projectId ?? defaultProject ?? store.activeProjects.first?.id)
        _taskId = State(initialValue: entry?.taskId)
        _notes = State(initialValue: entry?.notes ?? "")
        _durationText = State(initialValue: duration)
        initialDuration = duration
    }

    private var startsTimer: Bool {
        entry == nil && store.isSelectedDayToday && durationText.trimmed.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(entry == nil ? "New time entry" : "Edit time entry").font(.headline)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Project").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    Picker("Project", selection: $projectId) {
                        if projectId == nil { Text("Choose a project…").tag(Int64?.none) }
                        ForEach(store.projectGroups(including: entry?.projectId)) { group in
                            Section(group.title) {
                                ForEach(group.projects) { project in
                                    Text(project.name).tag(Optional(project.id))
                                }
                            }
                        }
                    }
                    .labelsHidden()
                }
                GridRow {
                    Text("Task").foregroundStyle(.secondary)
                    Picker("Task", selection: $taskId) {
                        Text("No task").tag(Int64?.none)
                        let options = store.taskOptions(including: entry?.taskId)
                        if !options.isEmpty { Divider() }
                        ForEach(options) { task in
                            Text(task.name).tag(Optional(task.id))
                        }
                    }
                    .labelsHidden()
                }
                GridRow(alignment: .top) {
                    Text("Notes").foregroundStyle(.secondary).padding(.top, 3)
                    TextField("Optional", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .notes)
                }
                GridRow {
                    Text("Time").foregroundStyle(.secondary)
                    HStack {
                        TextField("0:00", text: $durationText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 72)
                            .monospacedDigit()
                            .focused($focus, equals: .duration)
                        Text(timeHint).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            HStack {
                if let entry {
                    Button("Delete", role: .destructive) {
                        store.delete(entry)
                        onDone()
                    }
                }
                Spacer()
                Button("Cancel", action: onDone)
                    .keyboardShortcut(.cancelAction)
                Button(startsTimer ? "Start timer" : "Save entry", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(projectId == nil)
            }
        }
        .padding(14)
        .onAppear { focus = .notes }
    }

    private var timeHint: String {
        if entry?.isRunning == true { return "Timer running" }
        if entry == nil && store.isSelectedDayToday { return "Leave empty to start a timer" }
        return "e.g. 1:30, 1:30:15 or 1.5"
    }

    private func save() {
        guard let projectId else {
            error = "Choose a project."
            return
        }
        let text = durationText.trimmed

        if let entry {
            var seconds: Double?
            if text != initialDuration {
                guard let parsed = text.isEmpty ? 0 : DurationText.parse(text) else {
                    error = "Enter time like 1:30, 1.5 or 90m."
                    return
                }
                seconds = parsed
            }
            store.update(entry, projectId: projectId, taskId: taskId, notes: notes, seconds: seconds)
        } else if startsTimer {
            store.startTimer(projectId: projectId, taskId: taskId, notes: notes)
        } else {
            guard let seconds = DurationText.parse(text) else {
                error = text.isEmpty ? "Enter the time spent, like 1:30." : "Enter time like 1:30, 1.5 or 90m."
                return
            }
            store.addEntry(projectId: projectId, taskId: taskId, notes: notes, seconds: seconds, on: store.selectedDay)
        }
        onDone()
    }
}

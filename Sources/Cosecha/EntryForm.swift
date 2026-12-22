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
    @State private var confirmingDelete = false
    @State private var startText: String
    @State private var endText: String
    @State private var pickerSearching = false
    private let initialDuration: String
    private let initialStart: String
    private let initialEnd: String
    @FocusState private var focus: Field?

    private enum Field { case notes, duration, start, end }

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
        let start = entry?.startedAt.map(ClockTime.format) ?? ""
        let end = entry?.isRunning == true ? "" : entry?.endedAt.map(ClockTime.format) ?? ""
        _startText = State(initialValue: start)
        _endText = State(initialValue: end)
        initialStart = start
        initialEnd = end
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
                    ProjectPicker(selection: $projectId, including: entry?.projectId)
                }
                GridRow {
                    Text("Task").foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        TaskPicker(selection: $taskId, including: entry?.taskId)
                        FavoriteToggle(projectId: projectId, taskId: taskId)
                    }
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
                GridRow {
                    Text("From").foregroundStyle(.secondary)
                    HStack {
                        TextField("9:00", text: $startText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 88)
                            .monospacedDigit()
                            .focused($focus, equals: .start)
                        Text("to").foregroundStyle(.secondary)
                        TextField(entry?.isRunning == true ? "now" : "10:30", text: $endText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 88)
                            .monospacedDigit()
                            .focused($focus, equals: .end)
                            .disabled(entry?.isRunning == true)
                        Text("optional").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .onPreferenceChange(PickerSearchingKey.self) { pickerSearching = $0 }
            .onChange(of: startText) { fillDurationFromTimes() }
            .onChange(of: endText) { fillDurationFromTimes() }

            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }

            if let entry, confirmingDelete {
                DeleteConfirmation(onDelete: {
                    store.delete(entry)
                    onDone()
                }, onCancel: { confirmingDelete = false })
            } else {
                buttons
            }
        }
        .padding(14)
        .onAppear { focus = .notes }
    }

    private var buttons: some View {
        HStack {
            if entry != nil {
                Button("Delete…", role: .destructive) { confirmingDelete = true }
            }
            Spacer()
            Button("Cancel", action: onDone)
                .keyboardShortcut(pickerSearching ? nil : .cancelAction)
            Button(startsTimer ? "Start timer" : "Save entry", action: save)
                .keyboardShortcut(pickerSearching ? nil : .defaultAction)
                .disabled(projectId == nil)
        }
    }

    private var timeHint: String {
        if entry?.isRunning == true { return "Timer running" }
        if entry == nil && store.isSelectedDayToday { return "Leave empty to start a timer" }
        return "e.g. 33 (minutes) or 1:30"
    }

    /// Typing a start and end time fills in the duration.
    private func fillDurationFromTimes() {
        guard entry?.isRunning != true,
              let start = ClockTime.parse(startText, on: store.selectedDay),
              let end = ClockTime.parse(endText, on: store.selectedDay), end > start else { return }
        durationText = DurationText.format(end.timeIntervalSince(start))
    }

    /// Parses the optional From/To fields. Returns nil (and sets `error`) if they're invalid.
    private func parsedTimes() -> ClockRange? {
        let startInput = startText.trimmed, endInput = endText.trimmed
        let start = ClockTime.parse(startInput, on: store.selectedDay)
        let end = ClockTime.parse(endInput, on: store.selectedDay)
        if (!startInput.isEmpty && start == nil) || (!endInput.isEmpty && end == nil) {
            error = "Enter times of day like 9:00, 14:30 or 2:30pm."
            return nil
        }
        if let start, let end, end <= start {
            error = "The end time must be after the start time."
            return nil
        }
        if start == nil, end != nil {
            error = "Enter a start time too, or clear the end time."
            return nil
        }
        return ClockRange(start: start, end: end)
    }

    private func save() {
        guard let projectId else {
            error = "Choose a project."
            return
        }
        let text = durationText.trimmed
        guard var times = parsedTimes() else { return }
        let timesChanged = startText.trimmed != initialStart || endText.trimmed != initialEnd

        if let entry {
            var seconds: Double?
            if text != initialDuration {
                guard let parsed = text.isEmpty ? 0 : DurationText.parse(text) else {
                    error = "Enter minutes like 33, or hours like 1:30."
                    return
                }
                seconds = parsed
            }
            var newTimes: ClockRange?
            if timesChanged {
                if times.end == nil, let start = times.start, !entry.isRunning {
                    times.end = start.addingTimeInterval(seconds ?? entry.seconds)
                }
                newTimes = times
            } else if let seconds, let start = entry.startedAt, !entry.isRunning {
                // Duration edited: keep the end time consistent with the start.
                newTimes = ClockRange(start: start, end: start.addingTimeInterval(seconds))
            }
            store.update(entry, projectId: projectId, taskId: taskId, notes: notes, seconds: seconds, times: newTimes)
        } else if startsTimer && times.start == nil {
            store.startTimer(projectId: projectId, taskId: taskId, notes: notes)
        } else {
            guard let seconds = DurationText.parse(text) else {
                error = text.isEmpty ? "Enter the time spent (or a start and end time), like 1:30." : "Enter minutes like 33, or hours like 1:30."
                return
            }
            if let start = times.start, times.end == nil { times.end = start.addingTimeInterval(seconds) }
            store.addEntry(projectId: projectId, taskId: taskId, notes: notes, seconds: seconds, on: store.selectedDay, times: times)
        }
        onDone()
    }
}

import AppKit
import SwiftUI

/// Window for managing projects, tasks and clients.
struct ManageView: View {
    static let windowId = "manage"

    var body: some View {
        TabView {
            ProjectsTab().tabItem { Text("Projects") }
            TasksTab().tabItem { Text("Tasks") }
            ClientsTab().tabItem { Text("Clients") }
            TimerTab().tabItem { Text("Timer") }
            DataTab().tabItem { Text("Data") }
        }
        .padding()
        .frame(minWidth: 560, minHeight: 380)
    }
}

private struct ProjectsTab: View {
    @Environment(Store.self) private var store
    @State private var showArchived = false
    @State private var newName = ""
    @State private var newClientId: Int64?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            List {
                ForEach(store.projects.filter { showArchived || !$0.archived }) { project in
                    ProjectRow(project: project)
                }
            }
            .overlay {
                if store.projects.isEmpty { Text("No projects yet.").foregroundStyle(.secondary) }
            }
            HStack {
                TextField("New project", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(add)
                ClientPicker(selection: $newClientId, keep: nil)
                    .frame(width: 170)
                Button("Add Project", action: add).disabled(newName.trimmed.isEmpty)
            }
            Toggle("Show archived", isOn: $showArchived)
        }
    }

    private func add() {
        store.addProject(name: newName, clientId: newClientId)
        newName = ""
    }
}

private struct ProjectRow: View {
    @Environment(Store.self) private var store
    let project: Project
    @State private var name: String
    @FocusState private var focused: Bool

    init(project: Project) {
        self.project = project
        _name = State(initialValue: project.name)
    }

    var body: some View {
        HStack {
            ColorPicker("Color", selection: Binding(
                get: { Color(hex: project.colorHex) },
                set: { color in
                    var updated = project
                    updated.colorHex = color.hexString
                    if updated.colorHex != project.colorHex { store.updateProject(updated) }
                }
            ), supportsOpacity: false)
            .labelsHidden()

            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { if !focused { commit() } }

            ClientPicker(selection: Binding(
                get: { project.clientId },
                set: { clientId in
                    var updated = project
                    updated.clientId = clientId
                    store.updateProject(updated)
                }
            ), keep: project.clientId)
            .frame(width: 170)

            Button(project.archived ? "Unarchive" : "Archive") {
                var updated = project
                updated.archived.toggle()
                store.updateProject(updated)
            }
        }
        .opacity(project.archived ? 0.55 : 1)
    }

    private func commit() {
        guard name.trimmed != project.name else { return }
        guard !name.trimmed.isEmpty else { name = project.name; return }
        var updated = project
        updated.name = name
        store.updateProject(updated)
    }
}

private struct ClientPicker: View {
    @Environment(Store.self) private var store
    @Binding var selection: Int64?
    let keep: Int64?

    var body: some View {
        Picker("Client", selection: $selection) {
            Text("No client").tag(Int64?.none)
            ForEach(store.clients.filter { !$0.archived || $0.id == keep }) { client in
                Text(client.name).tag(Optional(client.id))
            }
        }
        .labelsHidden()
    }
}

private struct TasksTab: View {
    @Environment(Store.self) private var store

    var body: some View {
        NamedList(
            items: store.tasks.map { NamedItem(id: $0.id, name: $0.name, archived: $0.archived) },
            noun: "task",
            footnote: "Tasks are shared across projects (e.g. Design, Development, Meetings) and are optional on entries.",
            add: { store.addTask(name: $0) },
            update: { store.updateTask(TaskItem(id: $0.id, name: $0.name, archived: $0.archived)) }
        )
    }
}

private struct ClientsTab: View {
    @Environment(Store.self) private var store

    var body: some View {
        NamedList(
            items: store.clients.map { NamedItem(id: $0.id, name: $0.name, archived: $0.archived) },
            noun: "client",
            footnote: "Clients group projects in the project picker.",
            add: { store.addClient(name: $0) },
            update: { store.updateClient(Client(id: $0.id, name: $0.name, archived: $0.archived)) }
        )
    }
}

private struct NamedItem: Identifiable, Hashable {
    var id: Int64
    var name: String
    var archived: Bool
}

private struct NamedList: View {
    let items: [NamedItem]
    let noun: String
    let footnote: String
    let add: (String) -> Void
    let update: (NamedItem) -> Void
    @State private var showArchived = false
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            List {
                ForEach(items.filter { showArchived || !$0.archived }) { item in
                    NamedRow(item: item, update: update)
                }
            }
            .overlay {
                if items.isEmpty { Text("No \(noun)s yet.").foregroundStyle(.secondary) }
            }
            HStack {
                TextField("New \(noun)", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(submit)
                Button("Add \(noun.capitalized)", action: submit).disabled(newName.trimmed.isEmpty)
            }
            HStack {
                Toggle("Show archived", isOn: $showArchived)
                Spacer()
                Text(footnote).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func submit() {
        add(newName)
        newName = ""
    }
}

private struct NamedRow: View {
    let item: NamedItem
    let update: (NamedItem) -> Void
    @State private var name: String
    @FocusState private var focused: Bool

    init(item: NamedItem, update: @escaping (NamedItem) -> Void) {
        self.item = item
        self.update = update
        _name = State(initialValue: item.name)
    }

    var body: some View {
        HStack {
            TextField("Name", text: $name)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { if !focused { commit() } }
            Button(item.archived ? "Unarchive" : "Archive") {
                var updated = item
                updated.archived.toggle()
                update(updated)
            }
        }
        .opacity(item.archived ? 0.55 : 1)
    }

    private func commit() {
        guard name.trimmed != item.name else { return }
        guard !name.trimmed.isEmpty else { name = item.name; return }
        var updated = item
        updated.name = name
        update(updated)
    }
}

struct TimerTab: View {
    @Environment(Store.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            LaunchAtLoginSection()
            Section {
                Toggle("When the Mac goes to sleep or the lid closes", isOn: $store.autoStopSettings.onSleep)
                Toggle("When the screen locks", isOn: $store.autoStopSettings.onScreenLock)
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("When Cosecha quits or the Mac shuts down", isOn: $store.autoStopSettings.onQuit)
                    Text("If Cosecha closes unexpectedly, the timer stops at the last moment it was running.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Toggle("Every day at", isOn: $store.autoStopSettings.atTimeEnabled)
                    DatePicker("Stop time", selection: stopTime, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .disabled(!store.autoStopSettings.atTimeEnabled)
                }
            } header: {
                Text("Stop the timer automatically")
            } footer: {
                Text("Time is cut at the moment it happens, so time asleep or locked is never counted.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var stopTime: Binding<Date> {
        Binding {
            let minutes = store.autoStopSettings.atMinuteOfDay
            return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            store.autoStopSettings.atMinuteOfDay = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
    }
}

struct LaunchAtLoginSection: View {
    private let launchAtLogin = LaunchAtLogin.shared

    var body: some View {
        Section {
            Toggle("Open Cosecha when I log in", isOn: Binding {
                launchAtLogin.isEnabled || launchAtLogin.needsApproval
            } set: {
                launchAtLogin.setEnabled($0)
            })
            if launchAtLogin.needsApproval {
                HStack {
                    Text("macOS needs you to allow Cosecha in Login Items.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Open Login Items…") { launchAtLogin.openLoginItemsSettings() }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            if let error = launchAtLogin.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Startup")
        }
        .onAppear { launchAtLogin.refresh() }
    }
}

private struct DataTab: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Everything is stored locally in a SQLite database:")
            Text(store.databasePath)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.databasePath)])
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

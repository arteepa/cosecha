import AppKit
import SwiftUI

/// A page of the Manage window. The sidebar splits what you track (projects, tasks…)
/// from how the app behaves (general, shortcuts, data).
enum ManageSection: String, CaseIterable, Identifiable {
    case projects, tasks, clients, favorites, billing
    case general, shortcuts, data

    var id: String { rawValue }

    var title: String {
        switch self {
        case .projects: return "Projects"
        case .tasks: return "Tasks"
        case .clients: return "Clients"
        case .favorites: return "Favorites"
        case .billing: return "Billing"
        case .general: return "General"
        case .shortcuts: return "Shortcuts"
        case .data: return "Data & Backups"
        }
    }

    var symbol: String {
        switch self {
        case .projects: return "folder"
        case .tasks: return "checklist"
        case .clients: return "person.2"
        case .favorites: return "star"
        case .billing: return "dollarsign.circle"
        case .general: return "gearshape"
        case .shortcuts: return "command"
        case .data: return "externaldrive"
        }
    }

    enum Group: CaseIterable {
        case workspace, app
        var title: String { self == .workspace ? "Workspace" : "Settings" }
    }

    var group: Group {
        switch self {
        case .projects, .tasks, .clients, .favorites, .billing: return .workspace
        case .general, .shortcuts, .data: return .app
        }
    }

    /// Form pages bring their own insets; list pages need padding around them.
    var isForm: Bool {
        switch self {
        case .billing, .general, .shortcuts, .data: return true
        case .projects, .tasks, .clients, .favorites: return false
        }
    }
}

/// Which page the Manage window shows. Set it before opening the window to land on a page
/// (e.g. Reports → Billing); it is remembered between launches.
@MainActor
@Observable
final class ManageNavigation {
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "manageSection"

    var section: ManageSection {
        didSet { defaults.set(section.rawValue, forKey: Self.key) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        section = defaults.string(forKey: Self.key).flatMap(ManageSection.init(rawValue:)) ?? .projects
    }
}

/// Window for managing projects, tasks and clients, plus the app's settings.
struct ManageView: View {
    static let windowId = "manage"
    @Environment(ManageNavigation.self) private var navigation

    var body: some View {
        NavigationSplitView {
            List(selection: selection) {
                ForEach(ManageSection.Group.allCases, id: \.self) { group in
                    Section(group.title) {
                        ForEach(ManageSection.allCases.filter { $0.group == group }) { section in
                            Label(section.title, systemImage: section.symbol).tag(section)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 180, max: 240)
        } detail: {
            page(navigation.section)
                .padding(navigation.section.isForm ? 0 : 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .navigationTitle(navigation.section.title)
        }
        .background(sectionShortcuts)
        .frame(minWidth: 760, minHeight: 460)
    }

    /// The sidebar can't be emptied: clicking blank space keeps the current page.
    private var selection: Binding<ManageSection?> {
        Binding(get: { navigation.section }, set: { if let section = $0 { navigation.section = section } })
    }

    @ViewBuilder
    private func page(_ section: ManageSection) -> some View {
        switch section {
        case .projects: ProjectsTab()
        case .tasks: TasksTab()
        case .clients: ClientsTab()
        case .favorites: FavoritesTab()
        case .billing: BillingTab()
        case .general: TimerTab()
        case .shortcuts: ShortcutsTab()
        case .data: DataTab()
        }
    }

    /// ⌘1…⌘8 jump to a page, in sidebar order.
    private var sectionShortcuts: some View {
        ForEach(Array(ManageSection.allCases.enumerated()), id: \.element) { index, section in
            Button(section.title) { navigation.section = section }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
        }
        .hidden()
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

            RateField(rate: project.hourlyRate, placeholder: "Default") { rate in
                var updated = project
                updated.hourlyRate = rate
                store.updateProject(updated)
            }
            .id("p\(project.id)-\(project.hourlyRate ?? -1)")
            .disabled(!project.billable)
            .help(project.billable
                ? "Hourly rate for this project. Empty uses the default rate."
                : "Non-billable project. Turn on Billable in Billing to set a rate.")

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
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var store = store
        @Bindable var settings = settings
        Form {
            LaunchAtLoginSection()
            Section {
                Toggle("Ask what to do with idle time", isOn: $settings.idleDetectionEnabled)
                Stepper(value: $settings.idleThresholdMinutes, in: 1...120) {
                    Text("Idle after \(settings.idleThresholdMinutes) minute\(settings.idleThresholdMinutes == 1 ? "" : "s") without keyboard or mouse")
                }
                .disabled(!settings.idleDetectionEnabled)
            } header: {
                Text("Idle time")
            } footer: {
                Text("When you come back you can keep the idle time, remove it, stop the timer when you went idle, or move it to a new entry. Sleep is idle time too when Cosecha doesn't ask about sleep below.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section {
                Toggle("When the Mac goes to sleep or the lid closes", isOn: $store.autoStopSettings.onSleep)
                Toggle("When the screen locks", isOn: $store.autoStopSettings.onScreenLock)
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("When Cosecha quits or the Mac shuts down", isOn: $store.autoStopSettings.onQuit)
                    Text("If Cosecha closes unexpectedly, it asks from the last moment it was running.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Toggle("Every day at", isOn: $store.autoStopSettings.atTimeEnabled)
                    DatePicker("Daily time", selection: stopTime, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .disabled(!store.autoStopSettings.atTimeEnabled)
                }
            } header: {
                Text("Ask about time away")
            } footer: {
                Text("The timer keeps running. When you're back, a window asks whether to keep the time since then, remove it and keep timing, or remove it and stop the timer at that moment. Time away counts from your last keyboard or mouse input when you were idle before it.")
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

struct ShortcutsTab: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Form {
            Section {
                ForEach(ShortcutAction.allCases) { action in
                    LabeledContent {
                        ShortcutRecorder(shortcut: settings.shortcut(for: action)) {
                            AppController.shared.setShortcut($0, for: action)
                        }
                    } label: {
                        Text(action.title)
                        if settings.unavailableShortcuts.contains(action) {
                            Text("Already used by another app. Pick a different combination.")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                }
            } header: {
                Text("Global shortcuts")
            } footer: {
                HStack {
                    Text("They work from any app. Use at least one of ⌘ ⌥ ⌃.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore Defaults") { AppController.shared.restoreDefaultShortcuts() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct DataTab: View {
    @Environment(Store.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(BackupManager.self) private var backups

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section("Database") {
                Text("Everything is stored locally in a SQLite database:")
                HStack {
                    Text(store.databasePath)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(2)
                    Spacer()
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: store.databasePath)])
                    }
                }
            }
            Section("Backups") {
                Toggle("Back up automatically every day", isOn: $settings.backupsEnabled)
                Picker("Location", selection: Binding(
                    get: { settings.backupLocation },
                    set: { location in
                        if location == .custom { backups.chooseCustomFolder() } else { settings.backupLocation = location }
                    }
                )) {
                    ForEach(BackupLocation.allCases) { location in
                        Text(location.title).tag(location)
                            .disabled(location == .iCloudDrive && !BackupLocation.iCloudDriveAvailable)
                    }
                }
                LabeledContent("Folder") {
                    HStack {
                        Text(backups.folder.path)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        if settings.backupLocation == .custom {
                            Button("Change…") { backups.chooseCustomFolder() }
                        }
                    }
                }
                Stepper("Keep the last \(settings.backupsToKeep) backups", value: $settings.backupsToKeep, in: 1...90)
                HStack {
                    Button("Back Up Now") { backups.backUpNow() }
                    Button("Show Backups") { backups.showInFinder() }
                    Spacer()
                    if let error = backups.lastError {
                        Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
                    } else if let last = settings.lastBackupAt {
                        Text("Last backup \(last.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("No backups yet").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("To restore one, quit Cosecha and put the backup in place of cosecha.sqlite (keep the name cosecha.sqlite and remove any cosecha.sqlite-wal and -shm files next to it).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}

/// Billable flags, hourly rates and currency.
struct BillingTab: View {
    @Environment(Store.self) private var store
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section {
                Picker("Currency", selection: $settings.currencyCode) {
                    ForEach(currencies, id: \.self) { code in
                        Text("\(code) – \(Locale.current.localizedString(forCurrencyCode: code) ?? code)").tag(code)
                    }
                }
                LabeledContent("Default hourly rate") {
                    RateField(rate: settings.defaultHourlyRate, placeholder: "None") { settings.defaultHourlyRate = $0 }
                        .id(settings.defaultHourlyRate)
                }
            } footer: {
                Text("An entry is billable when its project and its task are both billable. Its rate is the task's rate if set, otherwise the project's, otherwise the default.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Projects") {
                ForEach(store.activeProjects) { project in
                    HStack {
                        Circle().fill(Color(hex: project.colorHex)).frame(width: 9, height: 9)
                        Text(project.name)
                        if let client = store.client(project.clientId) {
                            Text(client.name).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Billable", isOn: Binding(get: { project.billable }, set: { value in
                            var updated = project
                            updated.billable = value
                            store.updateProject(updated)
                        }))
                        .toggleStyle(.checkbox)
                        RateField(rate: project.hourlyRate, placeholder: "Default") { rate in
                            var updated = project
                            updated.hourlyRate = rate
                            store.updateProject(updated)
                        }
                        .id("p\(project.id)-\(project.hourlyRate ?? -1)")
                        .disabled(!project.billable)
                    }
                }
            }
            Section("Tasks") {
                ForEach(store.tasks.filter { !$0.archived }) { task in
                    HStack {
                        Text(task.name)
                        Spacer()
                        Toggle("Billable", isOn: Binding(get: { task.billable }, set: { value in
                            var updated = task
                            updated.billable = value
                            store.updateTask(updated)
                        }))
                        .toggleStyle(.checkbox)
                        RateField(rate: task.hourlyRate, placeholder: "Project's") { rate in
                            var updated = task
                            updated.hourlyRate = rate
                            store.updateTask(updated)
                        }
                        .id("t\(task.id)-\(task.hourlyRate ?? -1)")
                        .disabled(!task.billable)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var currencies: [String] {
        var codes = Set(Locale.commonISOCurrencyCodes)
        codes.insert(settings.currencyCode)
        return codes.sorted()
    }
}

/// Hourly rate input. Empty means "not set"; commits on Return or when focus leaves.
struct RateField: View {
    let rate: Double?
    let placeholder: String
    let onCommit: (Double?) -> Void
    @State private var text: String
    @FocusState private var focused: Bool

    init(rate: Double?, placeholder: String, onCommit: @escaping (Double?) -> Void) {
        self.rate = rate
        self.placeholder = placeholder
        self.onCommit = onCommit
        _text = State(initialValue: rate.map(Self.format) ?? "")
    }

    var body: some View {
        HStack(spacing: 3) {
            TextField("Hourly rate", text: $text, prompt: Text(placeholder))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
                .focused($focused)
                .onSubmit(commit)
                .onChange(of: focused) { if !focused { commit() } }
            Text("/h").foregroundStyle(.secondary)
        }
    }

    static func format(_ rate: Double) -> String {
        String(format: rate == rate.rounded() ? "%.0f" : "%.2f", rate)
    }

    static func parse(_ text: String) -> Double?? {
        let cleaned = text.trimmed.replacingOccurrences(of: ",", with: ".")
        if cleaned.isEmpty { return .some(nil) }
        guard let value = Double(cleaned), value >= 0, value.isFinite else { return nil }
        return .some(value)
    }

    private func commit() {
        guard let parsed = Self.parse(text) else {
            text = rate.map(Self.format) ?? ""
            return
        }
        if parsed != rate { onCommit(parsed) }
    }
}

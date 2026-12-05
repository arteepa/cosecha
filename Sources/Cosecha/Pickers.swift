import SwiftUI

/// Project field with type-to-search. Closed, it looks like a popup button; clicked, it
/// opens an inline search list (most-used projects first, then all grouped by client).
/// Arrow keys move the highlight, Return picks, Escape closes. Inline rather than a
/// popover so it works inside the menu bar window without closing it.
/// `including` keeps an archived project selectable when editing an entry that uses it.
struct ProjectPicker: View {
    @Environment(Store.self) private var store
    @Binding var selection: Int64?
    var including: Int64? = nil

    @State private var searching: Bool
    @State private var query = ""
    @State private var highlighted: Int64?
    @FocusState private var fieldFocused: Bool

    init(selection: Binding<Int64?>, including: Int64? = nil, startSearching: Bool = false) {
        _selection = selection
        self.including = including
        _searching = State(initialValue: startSearching)
    }

    var body: some View {
        Group {
            if searching { searchList } else { closedField }
        }
        .preference(key: PickerSearchingKey.self, value: searching)
    }

    private var closedField: some View {
        Button {
            query = ""
            highlighted = selection ?? sections.first?.projects.first?.id
            searching = true
        } label: {
            HStack(spacing: 6) {
                if let project = store.project(selection) {
                    Circle().fill(Color(hex: project.colorHex)).frame(width: 8, height: 8)
                    Text(project.name).lineLimit(1)
                    if let client = store.client(project.clientId) {
                        Text(client.name).foregroundStyle(.secondary).lineLimit(1)
                    }
                } else {
                    Text("Choose a project…").foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: .separatorColor)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose a project (type to search)")
    }

    private var searchList: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Search projects or clients", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($fieldFocused)
                .onSubmit { pick(highlighted ?? order.first) }
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onKeyPress(.escape) { searching = false; return .handled }
                .onChange(of: query) { highlighted = order.first }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if sections.isEmpty {
                            Text("No matching projects").foregroundStyle(.secondary).padding(8)
                        }
                        ForEach(sections) { section in
                            Text(section.title.uppercased())
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8)
                                .padding(.top, 6)
                                .padding(.bottom, 2)
                            ForEach(section.projects) { project in
                                row(project).id("\(section.id)-\(project.id)")
                            }
                        }
                    }
                }
                .frame(height: 170)
                .onChange(of: highlighted) {
                    if let highlighted, let section = sections.first(where: { $0.projects.contains { $0.id == highlighted } }) {
                        proxy.scrollTo("\(section.id)-\(highlighted)")
                    }
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(nsColor: .separatorColor)))
        }
        .onAppear {
            fieldFocused = true
            if highlighted == nil { highlighted = selection ?? order.first }
        }
    }

    private func row(_ project: Project) -> some View {
        let isHighlighted = project.id == highlighted
        return Button { pick(project.id) } label: {
            HStack(spacing: 6) {
                Circle().fill(Color(hex: project.colorHex)).frame(width: 8, height: 8)
                Text(project.name).lineLimit(1)
                if !query.trimmed.isEmpty, let client = store.client(project.clientId) {
                    Text(client.name).foregroundStyle(isHighlighted ? .white.opacity(0.8) : .secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if project.id == selection { Image(systemName: "checkmark").font(.caption) }
            }
            .foregroundStyle(isHighlighted ? .white : .primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(isHighlighted ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 3)
        .onHover { if $0 { highlighted = project.id } }
    }

    private struct Section: Identifiable {
        let id: String
        let title: String
        let projects: [Project]
    }

    private var sections: [Section] {
        let query = query.trimmed
        if !query.isEmpty {
            let matches = store.searchProjects(query, including: including)
            return matches.isEmpty ? [] : [Section(id: "matches", title: "Matches", projects: matches)]
        }
        var result: [Section] = []
        let frequent = store.frequentProjects()
        if !frequent.isEmpty { result.append(Section(id: "frequent", title: "Most used", projects: frequent)) }
        for group in store.projectGroups(including: including) {
            result.append(Section(id: group.id, title: group.title, projects: group.projects))
        }
        return result
    }

    /// Keyboard order: each project once, in display order.
    private var order: [Int64] {
        var seen = Set<Int64>()
        return sections.flatMap(\.projects).map(\.id).filter { seen.insert($0).inserted }
    }

    private func move(_ step: Int) {
        let order = self.order
        guard !order.isEmpty else { return }
        let index = highlighted.flatMap { order.firstIndex(of: $0) } ?? (step > 0 ? -1 : order.count)
        highlighted = order[min(max(index + step, 0), order.count - 1)]
    }

    private func pick(_ id: Int64?) {
        guard let id else { return }
        selection = id
        searching = false
    }
}

/// True while a `ProjectPicker` search list is open, so forms can free up Return and Escape.
struct PickerSearchingKey: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct TaskPicker: View {
    @Environment(Store.self) private var store
    @Binding var selection: Int64?
    var including: Int64? = nil

    var body: some View {
        Picker("Task", selection: $selection) {
            Text("No task").tag(Int64?.none)
            let options = store.taskOptions(including: including)
            if !options.isEmpty { Divider() }
            ForEach(options) { task in
                Text(task.name).tag(Optional(task.id))
            }
        }
        .labelsHidden()
    }
}

/// Star that pins the chosen project + task as a favorite.
struct FavoriteToggle: View {
    @Environment(Store.self) private var store
    let projectId: Int64?
    let taskId: Int64?

    var body: some View {
        let isFavorite = projectId.map { store.isFavorite(projectId: $0, taskId: taskId) } ?? false
        Button {
            if let projectId { store.toggleFavorite(projectId: projectId, taskId: taskId) }
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .foregroundStyle(isFavorite ? Color.yellow : .secondary)
        }
        .buttonStyle(.borderless)
        .disabled(projectId == nil)
        .help(isFavorite ? "Remove this project and task from favorites" : "Add this project and task to favorites")
    }
}

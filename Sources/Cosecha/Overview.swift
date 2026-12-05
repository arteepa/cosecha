import SwiftUI

/// The selected day's week, one column per day with its total. Click a day to open it.
struct WeekBar: View {
    @Environment(Store.self) private var store

    var body: some View {
        let today = store.today
        HStack(spacing: 2) {
            ForEach(store.weekDays) { day in
                let selected = day.date == store.selectedDay
                let isToday = day.date == today
                Button { store.selectedDay = day.date } label: {
                    VStack(spacing: 1) {
                        Text(day.date.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.caption2.weight(isToday ? .bold : .regular))
                            .foregroundStyle(isToday ? Color.accentColor : .secondary)
                        Text(day.total > 0 ? DurationText.format(day.total) : "–")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(day.total > 0 ? .primary : .tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(selected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(day.date.formatted(date: .complete, time: .omitted) + ": " + DurationText.format(day.total))
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }
}

/// One-click timers for pinned project + task pairs.
struct FavoritesBar: View {
    @Environment(Store.self) private var store

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Image(systemName: "star.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
                    .help("Favorites: click one to start its timer")
                ForEach(store.visibleFavorites) { favorite in
                    chip(favorite)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }

    private func chip(_ favorite: Favorite) -> some View {
        let project = store.project(favorite.projectId)
        let task = store.task(favorite.taskId)
        let title = [project?.name, task?.name].compactMap { $0 }.joined(separator: " · ")
        return Button { store.start(favorite) } label: {
            HStack(spacing: 5) {
                Circle().fill(Color(hex: project?.colorHex ?? "#888888")).frame(width: 7, height: 7)
                Text(title).lineLimit(1)
                Image(systemName: "play.fill").font(.system(size: 8)).foregroundStyle(.secondary)
            }
            .font(.callout)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(.quaternary.opacity(0.7), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Start a timer for \(title)")
        .contextMenu {
            Button("Start timer") { store.start(favorite) }
            Button("Remove from favorites") {
                store.removeFavorite(projectId: favorite.projectId, taskId: favorite.taskId)
            }
        }
    }
}

/// Money in the user's currency, e.g. "$8,758.38", or "$8,758" with `wholeUnits`.
enum MoneyText {
    static func format(_ amount: Double, currency: String, wholeUnits: Bool = false) -> String {
        let style = FloatingPointFormatStyle<Double>.Currency(code: currency)
        return amount.formatted(wholeUnits ? style.precision(.fractionLength(0)) : style)
    }
}

/// Totals for today, yesterday, this week and this month, with their billable amounts.
struct SummaryPanel: View {
    @Environment(Store.self) private var store
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let summary = store.summary
        let amounts = store.summaryAmounts(defaultRate: settings.defaultHourlyRate)
        let showAmounts = amounts.month > 0 || amounts.week > 0 || amounts.yesterday > 0 || amounts.today > 0
        HStack(spacing: 6) {
            tile("Today", summary.today, amount: showAmounts ? amounts.today : nil)
            tile("Yesterday", summary.yesterday, amount: showAmounts ? amounts.yesterday : nil)
            tile("This week", summary.week, amount: showAmounts ? amounts.week : nil)
            tile("This month", summary.month, amount: showAmounts ? amounts.month : nil)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func tile(_ title: String, _ seconds: Double, amount: Double?) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(DurationText.format(seconds)).font(.callout.monospacedDigit()).fontWeight(.medium)
            if let amount {
                Text(MoneyText.format(amount, currency: settings.currencyCode, wholeUnits: true))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help(MoneyText.format(amount, currency: settings.currencyCode) + " billable")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
    }
}

/// Manage window tab: add, reorder and remove favorites.
struct FavoritesTab: View {
    @Environment(Store.self) private var store
    @State private var projectId: Int64?
    @State private var taskId: Int64?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            List {
                ForEach(store.favorites) { favorite in
                    let project = store.project(favorite.projectId)
                    HStack {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        Circle().fill(Color(hex: project?.colorHex ?? "#888888")).frame(width: 9, height: 9)
                        Text(project?.name ?? "Unknown project")
                        if let task = store.task(favorite.taskId) {
                            Text("· \(task.name)").foregroundStyle(.secondary)
                        }
                        if project?.archived == true {
                            Text("archived").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove") {
                            store.removeFavorite(projectId: favorite.projectId, taskId: favorite.taskId)
                        }
                    }
                }
                .onMove { store.moveFavorites(from: $0, to: $1) }
            }
            .overlay {
                if store.favorites.isEmpty {
                    Text("No favorites yet. Add one below, or with the star in an entry's form.")
                        .foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top) {
                ProjectPicker(selection: $projectId)
                    .frame(width: 230)
                TaskPicker(selection: $taskId)
                    .frame(width: 150)
                Button("Add Favorite") {
                    if let projectId { store.addFavorite(projectId: projectId, taskId: taskId) }
                }
                .disabled(projectId.map { store.isFavorite(projectId: $0, taskId: taskId) } ?? true)
            }
            Text("Favorites appear at the top of the menu bar window; one click starts a timer. Drag to reorder.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

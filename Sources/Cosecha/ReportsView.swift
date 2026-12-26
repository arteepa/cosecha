import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Local reports: totals by client, project, task or day for any range, plus CSV export.
struct ReportsView: View {
    static let windowId = "reports"

    @Environment(Store.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(ManageNavigation.self) private var manage
    @Environment(\.openWindow) private var openWindow
    @State private var period: ReportPeriod
    @State private var customStart: Date
    @State private var customEnd: Date
    @State private var filter = ReportFilter()
    @State private var grouping: ReportGrouping = .projects
    @State private var exportStatus: String?

    init(period: ReportPeriod = .thisMonth) {
        _period = State(initialValue: period)
        let today = Calendar.current.startOfDay(for: Date())
        _customStart = State(initialValue: Calendar.current.date(byAdding: .day, value: -6, to: today) ?? today)
        _customEnd = State(initialValue: today)
    }

    private var range: (start: Date, end: Date) {
        if let days = period.days(today: store.today, calendar: .current, firstTrackedDay: store.firstTrackedDay) {
            return days
        }
        let start = Calendar.current.startOfDay(for: customStart), end = Calendar.current.startOfDay(for: customEnd)
        return start <= end ? (start, end) : (end, start)
    }

    var body: some View {
        let range = self.range
        let report = store.report(from: range.start, to: range.end, filter: filter, defaultRate: settings.defaultHourlyRate)
        VStack(alignment: .leading, spacing: 14) {
            toolbar(report)
            filters
            tiles(report)
            if report.hasUnpricedBillableTime {
                HStack(spacing: 4) {
                    Label("Some billable time has no hourly rate.", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                    Button("Set rates…") {
                        manage.section = .billing
                        openWindow(id: ManageView.windowId)
                        NSApp.bringToFront()
                    }
                    .buttonStyle(.link)
                }
                .font(.caption)
            }
            HStack(alignment: .top, spacing: 14) {
                groupsPanel(report)
                    .frame(width: 300)
                entriesTable(report)
            }
        }
        .padding(16)
        .frame(minWidth: 940, minHeight: 560)
    }

    // MARK: - Sections

    private func toolbar(_ report: Report) -> some View {
        HStack(spacing: 10) {
            Picker("Period", selection: $period) {
                ForEach(ReportPeriod.allCases) { period in
                    if period == .custom { Divider() }
                    Text(period.title).tag(period)
                }
            }
            .labelsHidden()
            .frame(width: 150)
            if period == .custom {
                DatePicker("From", selection: $customStart, displayedComponents: .date).labelsHidden()
                Text("to").foregroundStyle(.secondary)
                DatePicker("To", selection: $customEnd, displayedComponents: .date).labelsHidden()
            } else {
                Text(rangeTitle(report))
                    .font(.headline)
            }
            Spacer()
            if let exportStatus {
                Text(exportStatus).font(.caption).foregroundStyle(.secondary)
            }
            Button {
                export(report)
            } label: {
                Label("Export CSV…", systemImage: "square.and.arrow.up")
            }
            .disabled(report.lines.isEmpty)
        }
    }

    private var filters: some View {
        HStack(spacing: 10) {
            Picker("Client", selection: $filter.clientId) {
                Text("All clients").tag(Int64?.none)
                Divider()
                ForEach(store.clients) { Text($0.name).tag(Optional($0.id)) }
            }
            .frame(width: 180)
            Picker("Project", selection: $filter.projectId) {
                Text("All projects").tag(Int64?.none)
                Divider()
                ForEach(store.projects.filter { filter.clientId == nil || $0.clientId == filter.clientId }) {
                    Text($0.name).tag(Optional($0.id))
                }
            }
            .frame(width: 200)
            Picker("Task", selection: $filter.taskId) {
                Text("All tasks").tag(Int64?.none)
                Divider()
                ForEach(store.tasks) { Text($0.name).tag(Optional($0.id)) }
            }
            .frame(width: 170)
            Picker("Billable", selection: $filter.billable) {
                ForEach(ReportFilter.Billable.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
            if filter != ReportFilter() {
                Button("Clear") { filter = ReportFilter() }
                    .buttonStyle(.link)
            }
        }
        .labelsHidden()
        .onChange(of: filter.clientId) {
            if let projectId = filter.projectId, store.project(projectId)?.clientId != filter.clientId, filter.clientId != nil {
                filter.projectId = nil
            }
        }
    }

    private func tiles(_ report: Report) -> some View {
        let total = report.totalSeconds, billable = report.billableSeconds
        let share = total > 0 ? Int((billable / total * 100).rounded()) : 0
        return HStack(spacing: 10) {
            tile("Total hours", DurationText.format(total), detail: String(format: "%.2f h", total / 3600))
            tile("Billable hours", DurationText.format(billable), detail: "\(share)% of total")
            tile("Non-billable hours", DurationText.format(total - billable), detail: String(format: "%.2f h", (total - billable) / 3600))
            tile("Billable amount", money(report.amount), detail: settings.defaultHourlyRate.map { "Default rate \(money($0))/h" } ?? "No default rate")
        }
    }

    private func tile(_ title: String, _ value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.monospacedDigit()).fontWeight(.semibold)
            Text(detail).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func groupsPanel(_ report: Report) -> some View {
        let groups = report.groups(by: grouping)
        let maximum = groups.map(\.seconds).max() ?? 0
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Group by", selection: $grouping) {
                ForEach(ReportGrouping.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            List(groups) { group in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if let color = group.colorHex {
                            Circle().fill(Color(hex: color)).frame(width: 8, height: 8)
                        }
                        Text(group.title).lineLimit(1)
                        Spacer()
                        Text(DurationText.format(group.seconds)).monospacedDigit()
                    }
                    GeometryReader { proxy in
                        let width = maximum > 0 ? proxy.size.width * group.seconds / maximum : 0
                        let billableWidth = group.seconds > 0 ? width * group.billableSeconds / group.seconds : 0
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.secondary.opacity(0.25)).frame(width: width)
                            Capsule().fill(Color.accentColor).frame(width: billableWidth)
                        }
                    }
                    .frame(height: 5)
                    HStack {
                        Text("Billable \(DurationText.format(group.billableSeconds))")
                        Spacer()
                        if group.amount > 0 { Text(money(group.amount)) }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
            }
            .overlay {
                if groups.isEmpty { Text("No time in this range.").foregroundStyle(.secondary) }
            }
        }
    }

    private func entriesTable(_ report: Report) -> some View {
        Table(report.lines) {
            TableColumn("Date") { line in
                Text(Report.dayTitle(line.entry.spentDate, calendar: .current, withYear: false))
            }
            .width(min: 80, ideal: 90)
            TableColumn("Project · Task") { line in
                VStack(alignment: .leading, spacing: 1) {
                    Text(line.project?.name ?? "Unknown project")
                    let detail = [line.task?.name, line.client?.name].compactMap { $0 }.joined(separator: " · ")
                    if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                }
            }
            .width(min: 110, ideal: 160)
            TableColumn("Notes") { line in
                Text(line.entry.notes).lineLimit(2).help(line.entry.notes)
            }
            .width(min: 80, ideal: 150)
            TableColumn("Time") { line in
                Text(DurationText.format(line.seconds))
                    .monospacedDigit()
                    .fontWeight(line.entry.isRunning ? .bold : .regular)
            }
            .width(70)
            TableColumn("Amount") { line in
                Text(line.billable ? money(line.amount) : "Non-billable")
                    .foregroundStyle(line.billable ? .primary : .secondary)
                    .monospacedDigit()
            }
            .width(min: 80, ideal: 90)
        }
    }

    // MARK: - Helpers

    private func rangeTitle(_ report: Report) -> String {
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated).year()
        if report.start == report.end { return report.start.formatted(style.weekday(.wide)) }
        return "\(report.start.formatted(style)) – \(report.end.formatted(style))"
    }

    private func money(_ amount: Double) -> String {
        amount.formatted(.currency(code: settings.currencyCode))
    }

    private func export(_ report: Report) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = CSVExport.suggestedFileName(for: report)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try CSVExport.csv(report, currency: settings.currencyCode).write(to: url, atomically: true, encoding: .utf8)
            exportStatus = "Exported \(report.lines.count) entries"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            exportStatus = "Export failed: \(error.localizedDescription)"
        }
    }
}

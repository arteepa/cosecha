import Foundation

enum ReportPeriod: String, CaseIterable, Identifiable {
    case today, yesterday, thisWeek, lastWeek, thisMonth, lastMonth, thisYear, allTime, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Today"
        case .yesterday: "Yesterday"
        case .thisWeek: "This week"
        case .lastWeek: "Last week"
        case .thisMonth: "This month"
        case .lastMonth: "Last month"
        case .thisYear: "This year"
        case .allTime: "All time"
        case .custom: "Custom range"
        }
    }

    /// First and last day (inclusive) of the period. `nil` for `.custom`.
    func days(today: Date, calendar: Calendar, firstTrackedDay: Date?) -> (start: Date, end: Date)? {
        func span(_ component: Calendar.Component, offset: Int) -> (Date, Date)? {
            guard let base = calendar.date(byAdding: component, value: offset, to: today),
                  let interval = calendar.dateInterval(of: component, for: base) else { return nil }
            return (interval.start, calendar.startOfDay(for: interval.end.addingTimeInterval(-1)))
        }
        switch self {
        case .today: return (today, today)
        case .yesterday:
            let day = calendar.date(byAdding: .day, value: -1, to: today) ?? today
            return (day, day)
        case .thisWeek: return span(.weekOfYear, offset: 0)
        case .lastWeek: return span(.weekOfYear, offset: -1)
        case .thisMonth: return span(.month, offset: 0)
        case .lastMonth: return span(.month, offset: -1)
        case .thisYear: return span(.year, offset: 0)
        case .allTime: return (min(firstTrackedDay ?? today, today), today)
        case .custom: return nil
        }
    }
}

struct ReportFilter: Equatable {
    enum Billable: String, CaseIterable, Identifiable {
        case all, billable, nonBillable
        var id: String { rawValue }
        var title: String {
            switch self {
            case .all: "All"
            case .billable: "Billable"
            case .nonBillable: "Non-billable"
            }
        }
    }

    var clientId: Int64?
    var projectId: Int64?
    var taskId: Int64?
    var billable: Billable = .all
}

enum ReportGrouping: String, CaseIterable, Identifiable {
    case clients, projects, tasks, days
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

/// One entry in a report, with its billing resolved.
struct ReportLine: Identifiable {
    let entry: TimeEntry
    let project: Project?
    let client: Client?
    let task: TaskItem?
    let seconds: Double
    let billable: Bool
    let rate: Double?

    var id: Int64 { entry.id }
    var hours: Double { seconds / 3600 }
    var amount: Double { billable ? (rate ?? 0) * hours : 0 }
}

struct ReportGroup: Identifiable {
    let id: String
    let title: String
    let colorHex: String?
    var seconds: Double = 0
    var billableSeconds: Double = 0
    var amount: Double = 0
}

struct Report {
    let start: Date
    let end: Date
    let lines: [ReportLine]

    var totalSeconds: Double { lines.reduce(0) { $0 + $1.seconds } }
    var billableSeconds: Double { lines.filter(\.billable).reduce(0) { $0 + $1.seconds } }
    var amount: Double { lines.reduce(0) { $0 + $1.amount } }
    /// Billable time with no rate anywhere (task, project or default): its amount shows as 0.
    var hasUnpricedBillableTime: Bool { lines.contains { $0.billable && $0.rate == nil && $0.seconds > 0 } }

    func groups(by grouping: ReportGrouping, calendar: Calendar = .current) -> [ReportGroup] {
        var groups: [String: ReportGroup] = [:]
        var order: [String] = []
        for line in lines {
            let key: String
            let title: String
            var color: String?
            switch grouping {
            case .clients:
                key = line.client.map { "c\($0.id)" } ?? "none"
                title = line.client?.name ?? "No client"
            case .projects:
                key = "p\(line.entry.projectId)"
                title = line.project?.name ?? "Unknown project"
                color = line.project?.colorHex
            case .tasks:
                key = line.task.map { "t\($0.id)" } ?? "none"
                title = line.task?.name ?? "No task"
            case .days:
                key = line.entry.spentDate
                title = Self.dayTitle(line.entry.spentDate, calendar: calendar)
            }
            if groups[key] == nil {
                groups[key] = ReportGroup(id: key, title: title, colorHex: color)
                order.append(key)
            }
            groups[key]!.seconds += line.seconds
            groups[key]!.billableSeconds += line.billable ? line.seconds : 0
            groups[key]!.amount += line.amount
        }
        let result = order.compactMap { groups[$0] }
        if grouping == .days { return result.sorted { $0.id < $1.id } }
        return result.sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.title < $1.title }
    }

    static func dayTitle(_ key: String, calendar: Calendar, withYear: Bool = true) -> String {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return key }
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        return date.formatted(withYear ? style.year() : style)
    }
}

extension Store {
    /// Builds a report for the days `start...end`. An entry is billable when its project and
    /// its task (if any) are; its rate is the task's, else the project's, else `defaultRate`.
    func report(from start: Date, to end: Date, filter: ReportFilter = ReportFilter(), defaultRate: Double? = nil) -> Report {
        let lines: [ReportLine] = entries(from: start, to: end).compactMap { entry in
            let project = project(entry.projectId)
            let task = task(entry.taskId)
            let client = client(project?.clientId)
            if let clientId = filter.clientId, project?.clientId != clientId { return nil }
            if let projectId = filter.projectId, entry.projectId != projectId { return nil }
            if let taskId = filter.taskId, entry.taskId != taskId { return nil }
            let billable = (project?.billable ?? true) && (task?.billable ?? true)
            switch filter.billable {
            case .all: break
            case .billable: if !billable { return nil }
            case .nonBillable: if billable { return nil }
            }
            return ReportLine(entry: entry, project: project, client: client, task: task,
                              seconds: entry.total(at: now), billable: billable,
                              rate: task?.hourlyRate ?? project?.hourlyRate ?? defaultRate)
        }
        return Report(start: start, end: end, lines: lines)
    }

    /// Billable amount, including running time, for the selected day's week.
    func weekAmount(defaultRate: Double?) -> Double {
        let week = selectedWeek
        return report(from: week.start, to: week.end, defaultRate: defaultRate).amount
    }

    /// Billable amount, including running time, for the selected day.
    func dayAmount(defaultRate: Double?) -> Double {
        report(from: selectedDay, to: selectedDay, defaultRate: defaultRate).amount
    }

    /// Billable amounts for today, yesterday, this week and this month, like `summary`.
    func summaryAmounts(defaultRate: Double?) -> TimeSummary {
        let periods: [ReportPeriod] = [.today, .yesterday, .thisWeek, .thisMonth]
        let amounts = periods.map { period -> Double in
            guard let days = period.days(today: today, calendar: calendar, firstTrackedDay: nil) else { return 0 }
            return report(from: days.start, to: days.end, defaultRate: defaultRate).amount
        }
        return TimeSummary(today: amounts[0], yesterday: amounts[1], week: amounts[2], month: amounts[3])
    }
}

/// RFC 4180 CSV: comma-separated, CRLF line breaks, fields quoted when needed.
enum CSVExport {
    static let header = ["Date", "Client", "Project", "Task", "Notes", "Start", "End", "Hours", "Duration",
                         "Billable", "Rate", "Amount", "Currency"]

    static func csv(_ report: Report, currency: String) -> String {
        var rows = [header]
        for line in report.lines {
            rows.append([
                line.entry.spentDate,
                text(line.client?.name ?? ""),
                text(line.project?.name ?? ""),
                text(line.task?.name ?? ""),
                text(line.entry.notes),
                line.entry.startedAt.map(clock) ?? "",
                line.entry.isRunning ? "" : line.entry.endedAt.map(clock) ?? "",
                number(line.hours),
                DurationText.format(line.seconds),
                line.billable ? "Yes" : "No",
                line.rate.map(number) ?? "",
                number(line.amount),
                currency,
            ])
        }
        return rows.map { $0.map(field).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }

    /// Quotes a field if it contains a comma, quote or line break; quotes are doubled.
    static func field(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Free text that a spreadsheet would run as a formula (=, +, -, @) gets a leading apostrophe.
    static func text(_ value: String) -> String {
        guard let first = value.first, "=+-@\t\r".contains(first) else { return value }
        return "'" + value
    }

    /// Always "1234.50": a dot and no grouping, whatever the locale, so spreadsheets parse it.
    static func number(_ value: Double) -> String { String(format: "%.2f", value) }

    private static func clock(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    static func suggestedFileName(for report: Report) -> String {
        let start = DayKey.string(report.start), end = DayKey.string(report.end)
        return start == end ? "Cosecha \(start).csv" : "Cosecha \(start) to \(end).csv"
    }
}

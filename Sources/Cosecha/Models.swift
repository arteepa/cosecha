import AppKit
import SwiftUI

struct Client: Identifiable, Hashable {
    var id: Int64
    var name: String
    var archived: Bool
}

struct Project: Identifiable, Hashable {
    var id: Int64
    var clientId: Int64?
    var name: String
    var colorHex: String
    var archived: Bool
    var billable: Bool = true
    /// Overrides the default rate; a task's own rate wins over this.
    var hourlyRate: Double? = nil
}

/// Named `TaskItem` to avoid clashing with Swift concurrency's `Task`.
struct TaskItem: Identifiable, Hashable {
    var id: Int64
    var name: String
    var archived: Bool
    /// Non-billable tasks (e.g. internal meetings) make their entries non-billable on any project.
    var billable: Bool = true
    var hourlyRate: Double? = nil
}

struct TimeEntry: Identifiable, Hashable {
    var id: Int64
    var projectId: Int64
    var taskId: Int64?
    var notes: String
    var spentDate: String
    var seconds: Double
    var timerStartedAt: Date?
    /// Wall-clock start and end, when known. Timers fill them in; manual entries may.
    var startedAt: Date? = nil
    var endedAt: Date? = nil

    var isRunning: Bool { timerStartedAt != nil }

    func total(at now: Date) -> Double {
        seconds + max(0, timerStartedAt.map { now.timeIntervalSince($0) } ?? 0)
    }
}

/// A pinned project + task pair that starts a timer in one click.
struct Favorite: Identifiable, Hashable {
    var id: Int64
    var projectId: Int64
    var taskId: Int64?
}

struct DayTotal: Identifiable, Equatable {
    let date: Date
    let key: String
    let total: Double
    var id: String { key }
}

struct TimeSummary: Equatable {
    var today: Double = 0
    var yesterday: Double = 0
    var week: Double = 0
    var month: Double = 0
}

/// Optional wall-clock range of an entry, as entered in the form.
struct ClockRange: Equatable {
    var start: Date?
    var end: Date?
}

struct ProjectGroup: Identifiable {
    let id: String
    let title: String
    let projects: [Project]
}

enum DayKey {
    static func string(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

/// Parses typed durations: a plain number is minutes ("33"); hours need a colon ("1:30", "1:30:15")
/// or an explicit unit ("2h"). This differs from Harvest, where a plain number is hours. Also
/// formats every duration Cosecha shows as H:MM:SS.
enum DurationText {
    static func parse(_ input: String) -> Double? {
        let text = input.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ".")
        guard !text.isEmpty else { return nil }

        if text.contains(":") {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard (2...3).contains(parts.count) else { return nil }
            let numbers = parts.map { $0.isEmpty ? 0 : Int($0) }
            guard let hours = numbers[0], let minutes = numbers[1], hours >= 0, (0..<60).contains(minutes) else { return nil }
            var seconds = 0
            if parts.count == 3 {
                guard let s = numbers[2], (0..<60).contains(s) else { return nil }
                seconds = s
            }
            return Double(hours * 3600 + minutes * 60 + seconds)
        }
        let isHours = text.hasSuffix("h")
        let hasUnit = isHours || text.hasSuffix("m")
        let number = hasUnit ? text.dropLast().trimmingCharacters(in: .whitespaces) : text
        guard let value = Double(number), value >= 0, value.isFinite else { return nil }
        return (value * (isHours ? 3600 : 60)).rounded()
    }

    /// "0:05:09", "12:00:00". Seconds are always shown so running totals visibly tick.
    static func format(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
    }

    /// Compact "1:05" (hours:minutes) for tight spots like the week bar and reports.
    static func short(_ seconds: Double) -> String {
        let minutes = max(0, Int(seconds) / 60)
        return String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    /// Words for prompts: "25 minutes", "1 hour, 5 minutes".
    static func spoken(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        formatter.unitsStyle = .full
        return formatter.string(from: max(60, seconds)) ?? short(seconds)
    }

    /// Decimal hours, e.g. 1.75, rounded to 2 places (for CSV and amounts).
    static func decimalHours(_ seconds: Double) -> Double {
        (max(0, seconds) / 3600 * 100).rounded() / 100
    }
}

/// Parses times of day: "9", "9:30", "930", "17:45", "9am", "2:15 pm", "9.30".
enum ClockTime {
    static func parse(_ input: String, on day: Date, calendar: Calendar = .current) -> Date? {
        // Formatted times may use a narrow no-break space before AM/PM; drop all whitespace.
        // Some locales write "a.m."/"p.m.".
        var text = input.lowercased().filter { !$0.isWhitespace }
            .replacingOccurrences(of: "a.m.", with: "am").replacingOccurrences(of: "p.m.", with: "pm")
            .replacingOccurrences(of: "a.m", with: "am").replacingOccurrences(of: "p.m", with: "pm")
            .replacingOccurrences(of: ".", with: ":")
        guard !text.isEmpty else { return nil }
        var meridiem: Character?
        if text.hasSuffix("m") { text.removeLast() }
        if let last = text.last, last == "a" || last == "p" {
            meridiem = last
            text.removeLast()
        }
        var hour: Int
        var minute = 0
        if text.contains(":") {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), parts[1].count == 2 else { return nil }
            hour = h
            minute = m
        } else {
            guard let value = Int(text), (1...4).contains(text.count) else { return nil }
            if text.count <= 2 {
                hour = value
            } else {
                hour = value / 100
                minute = value % 100
            }
        }
        guard (0..<60).contains(minute) else { return nil }
        if let meridiem {
            guard (1...12).contains(hour) else { return nil }
            if meridiem == "p" && hour < 12 { hour += 12 }
            if meridiem == "a" && hour == 12 { hour = 0 }
        }
        guard (0..<24).contains(hour) else { return nil }
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    }

    static func format(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

enum Palette {
    static let colors = ["#E8743B", "#19A979", "#5899DA", "#945ECF", "#ED4A7B", "#13A4B4", "#6C8893", "#BF399E"]
}

extension Color {
    init(hex: String) {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        let value = UInt64(text, radix: 16) ?? 0x888888
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    var hexString: String {
        guard let c = NSColor(self).usingColorSpace(.sRGB) else { return "#888888" }
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

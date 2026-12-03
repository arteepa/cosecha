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
}

/// Named `TaskItem` to avoid clashing with Swift concurrency's `Task`.
struct TaskItem: Identifiable, Hashable {
    var id: Int64
    var name: String
    var archived: Bool
}

struct TimeEntry: Identifiable, Hashable {
    var id: Int64
    var projectId: Int64
    var taskId: Int64?
    var notes: String
    var spentDate: String
    var seconds: Double
    var timerStartedAt: Date?

    var isRunning: Bool { timerStartedAt != nil }

    func total(at now: Date) -> Double {
        seconds + max(0, timerStartedAt.map { now.timeIntervalSince($0) } ?? 0)
    }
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

/// Parses and formats durations the way Harvest does: "1:30", "1.5" (hours), "90m", "2h".
enum DurationText {
    static func parse(_ input: String) -> Double? {
        let text = input.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ",", with: ".")
        guard !text.isEmpty else { return nil }

        if text.contains(":") {
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let hours = parts[0].isEmpty ? 0 : Int(parts[0]),
                  let minutes = parts[1].isEmpty ? 0 : Int(parts[1]),
                  hours >= 0, (0..<60).contains(minutes) else { return nil }
            return Double(hours * 3600 + minutes * 60)
        }
        if text.hasSuffix("m"), let minutes = Double(text.dropLast().trimmingCharacters(in: .whitespaces)), minutes >= 0 {
            return (minutes * 60).rounded()
        }
        let hoursText = text.hasSuffix("h") ? text.dropLast().trimmingCharacters(in: .whitespaces) : text
        guard let hours = Double(hoursText), hours >= 0, hours.isFinite else { return nil }
        return (hours * 3600).rounded()
    }

    static func format(_ seconds: Double) -> String {
        let totalMinutes = max(0, Int(seconds) / 60)
        return String(format: "%d:%02d", totalMinutes / 60, totalMinutes % 60)
    }

    /// Running-clock style with seconds, for the menu bar: "0:05:09", "12:00:00".
    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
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

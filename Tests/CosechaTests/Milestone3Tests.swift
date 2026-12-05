import Foundation
import SQLite3
import Testing
@testable import Cosecha

@Suite struct ClockTimeTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }
    var day: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 3))! }

    func hm(_ text: String) -> String? {
        ClockTime.parse(text, on: day, calendar: calendar).map {
            let c = calendar.dateComponents([.hour, .minute], from: $0)
            return String(format: "%02d:%02d", c.hour!, c.minute!)
        }
    }

    @Test func parsesCommonTimeFormats() {
        #expect(hm("9") == "09:00")
        #expect(hm("9:30") == "09:30")
        #expect(hm("930") == "09:30")
        #expect(hm("1745") == "17:45")
        #expect(hm("17:45") == "17:45")
        #expect(hm("9.15") == "09:15")
        #expect(hm("9am") == "09:00")
        #expect(hm("2:15 pm") == "14:15")
        #expect(hm("2:15\u{202F}PM") == "14:15")
        #expect(hm("12am") == "00:00")
        #expect(hm("12pm") == "12:00")
        #expect(hm("12:30p") == "12:30")
        #expect(hm("8:00 a.m.") == "08:00")
        #expect(hm("9:30\u{202F}p.m.") == "21:30")
    }

    @Test func rejectsNonsense() {
        #expect(hm("") == nil)
        #expect(hm("25:00") == nil)
        #expect(hm("9:7") == nil)
        #expect(hm("13pm") == nil)
        #expect(hm("9:60") == nil)
        #expect(hm("lunch") == nil)
    }
}

@MainActor
@Suite struct Milestone3StoreTests {
    let clock: TestClock
    let calendar: Calendar
    let store: Store
    let alpha: Int64
    let beta: Int64
    let gamma: Int64

    init() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2 // Monday
        self.calendar = calendar
        // Thursday, December 3, 2026, 09:00 UTC.
        clock = TestClock(calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9))!)
        let clock = self.clock
        store = try Store(databasePath: ":memory:", clock: { clock.now }, calendar: calendar)
        alpha = try #require(store.addProject(name: "Alpha", clientId: nil))
        beta = try #require(store.addProject(name: "Beta", clientId: nil))
        gamma = try #require(store.addProject(name: "Gamma", clientId: nil))
    }

    func day(_ offset: Int) -> Date { calendar.date(byAdding: .day, value: offset, to: store.today)! }

    @Test func timersRecordStartAndEndTimes() throws {
        let start = clock.now
        store.startTimer(projectId: alpha, taskId: nil, notes: "")
        #expect(store.running?.startedAt == start)
        #expect(store.running?.endedAt == nil)
        clock.advance(minutes: 45)
        store.stopRunning()
        let entry = try #require(store.entries.first)
        #expect(entry.startedAt == start)
        #expect(entry.endedAt == clock.now)

        // Resuming keeps the original start and clears the end until stopped again.
        clock.advance(minutes: 15)
        store.resume(entry)
        #expect(store.running?.startedAt == start)
        #expect(store.running?.endedAt == nil)
    }

    @Test func manualEntriesKeepOptionalTimes() throws {
        let from = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: store.today)!
        let to = calendar.date(bySettingHour: 8, minute: 30, second: 0, of: store.today)!
        store.addEntry(projectId: alpha, taskId: nil, notes: "early", seconds: 5400, on: store.today,
                       times: ClockRange(start: from, end: to))
        let entry = try #require(store.entries.first)
        #expect(entry.startedAt == from)
        #expect(entry.endedAt == to)

        store.update(entry, projectId: alpha, taskId: nil, notes: "early", seconds: nil, times: ClockRange())
        #expect(store.entries.first?.startedAt == nil)
        #expect(store.entries.first?.endedAt == nil)
        #expect(store.entries.first?.seconds == 5400.0)
    }

    @Test func weekBarAndSummaryIncludeRunningTime() {
        // Monday Nov 30 through Sunday Dec 6; today is Thursday Dec 3.
        store.addEntry(projectId: alpha, taskId: nil, notes: "", seconds: 3600, on: day(-3))      // Monday
        store.addEntry(projectId: alpha, taskId: nil, notes: "", seconds: 1800, on: day(-1))      // Wednesday
        store.addEntry(projectId: beta, taskId: nil, notes: "", seconds: 600, on: day(-1))
        store.addEntry(projectId: beta, taskId: nil, notes: "", seconds: 7200, on: day(-4))       // last Sunday, Nov 29
        store.addEntry(projectId: beta, taskId: nil, notes: "", seconds: 900, on: day(-40))       // October
        store.startTimer(projectId: alpha, taskId: nil, notes: "")
        clock.advance(minutes: 30)
        store.heartbeat()

        let week = store.weekDays
        #expect(week.count == 7)
        #expect(week.map(\.key).first == "2026-11-30")
        #expect(week.map(\.total) == [3600, 0, 2400, 1800, 0, 0, 0])
        #expect(store.weekTotal == 7800.0)

        let summary = store.summary
        #expect(summary.today == 1800.0)
        #expect(summary.yesterday == 2400.0)
        #expect(summary.week == 7800.0)
        #expect(summary.month == 4200.0) // December 2 and today; Nov 30 belongs to last month
    }

    @Test func selectingAnotherWeekMovesTheWeekBar() {
        store.selectedDay = day(-7)
        #expect(store.weekDays.first?.key == "2026-11-23")
        #expect(store.summary.today == 0.0) // the summary stays relative to today
    }

    @Test func favoritesAreUniqueOrderedAndStartTimers() throws {
        store.addTask(name: "Design")
        let task = try #require(store.tasks.first?.id)
        store.addFavorite(projectId: alpha, taskId: nil)
        store.addFavorite(projectId: beta, taskId: task)
        store.addFavorite(projectId: alpha, taskId: nil)
        #expect(store.favorites.count == 2)
        #expect(store.isFavorite(projectId: beta, taskId: task))
        #expect(!store.isFavorite(projectId: beta, taskId: nil))

        store.addFavorite(projectId: gamma, taskId: nil)
        store.moveFavorites(from: IndexSet(integer: 2), to: 0)
        #expect(store.favorites.map(\.projectId) == [gamma, alpha, beta])

        store.start(try #require(store.favorites.last))
        #expect(store.running?.projectId == beta)
        #expect(store.running?.taskId == task)

        store.toggleFavorite(projectId: beta, taskId: task)
        #expect(store.favorites.map(\.projectId) == [gamma, alpha])

        var archived = try #require(store.project(gamma))
        archived.archived = true
        store.updateProject(archived)
        #expect(store.visibleFavorites.map(\.projectId) == [alpha])
    }

    @Test func projectSearchPutsMostUsedFirst() {
        store.addClient(name: "Zeta Corp")
        let client = store.clients.first?.id
        var g = store.project(gamma)!
        g.clientId = client
        store.updateProject(g)
        for _ in 0..<3 { store.addEntry(projectId: gamma, taskId: nil, notes: "", seconds: 60, on: store.today) }
        store.addEntry(projectId: beta, taskId: nil, notes: "", seconds: 60, on: store.today)

        #expect(store.frequentProjects().map(\.id) == [gamma, beta])
        #expect(store.searchProjects("").map(\.id) == [gamma, beta, alpha])
        #expect(store.searchProjects("a").map(\.id) == [gamma, beta, alpha])
        #expect(store.searchProjects("zeta").map(\.id) == [gamma])
        #expect(store.searchProjects("alp").map(\.id) == [alpha])
    }
}

@MainActor
@Suite struct MigrationTests {
    @Test func upgradingFromVersion2BackfillsRunningStartTimes() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("cosecha-migration-\(UUID().uuidString).sqlite").path
        defer {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
        }
        var handle: OpaquePointer?
        #expect(sqlite3_open(path, &handle) == SQLITE_OK)
        let started = Date().addingTimeInterval(-600).timeIntervalSince1970
        let sql = Schema.migrations[0] + Schema.migrations[1] + """
            PRAGMA user_version = 2;
            INSERT INTO projects (name, created_at) VALUES ('Old', 0);
            INSERT INTO time_entries (project_id, notes, spent_date, seconds, timer_started_at, created_at, updated_at)
            VALUES (1, '', '2026-12-03', 0, \(started), 0, 0);
            INSERT INTO time_entries (project_id, notes, spent_date, seconds, created_at, updated_at)
            VALUES (1, '', '2026-12-02', 120, 0, 0);
            """
        #expect(sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)

        let store = try Store(databasePath: path)
        #expect(store.running?.startedAt?.timeIntervalSince1970 == started)
        store.selectedDay = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 2))!
        #expect(store.entries.first?.startedAt == nil)
        store.addFavorite(projectId: 1, taskId: nil)
        #expect(store.favorites.count == 1)
    }
}

import Foundation
import Testing
@testable import Cosecha

@MainActor
@Suite struct ReportTests {
    let clock: TestClock
    let calendar: Calendar
    let store: Store
    let acme: Int64
    let website: Int64
    let internalTools: Int64
    let design: Int64
    let meetings: Int64

    init() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        self.calendar = calendar
        clock = TestClock(calendar.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 12))!)
        let clock = self.clock
        store = try Store(databasePath: ":memory:", clock: { clock.now }, calendar: calendar)
        store.addClient(name: "Acme")
        acme = try #require(store.clients.first?.id)
        website = try #require(store.addProject(name: "Website", clientId: acme))
        internalTools = try #require(store.addProject(name: "Internal", clientId: nil))
        store.addTask(name: "Design")
        store.addTask(name: "Meetings")
        design = try #require(store.tasks.first { $0.name == "Design" }?.id)
        meetings = try #require(store.tasks.first { $0.name == "Meetings" }?.id)

        var site = try #require(store.project(website))
        site.hourlyRate = 100
        store.updateProject(site)
        var tools = try #require(store.project(internalTools))
        tools.billable = false
        store.updateProject(tools)
        var designTask = try #require(store.task(design))
        designTask.hourlyRate = 120
        store.updateTask(designTask)
        var meetingTask = try #require(store.task(meetings))
        meetingTask.billable = false
        store.updateTask(meetingTask)

        let today = store.today
        let monday = calendar.date(byAdding: .day, value: -3, to: today)!
        store.addEntry(projectId: website, taskId: design, notes: "Mockups", seconds: 7200, on: monday)   // 2h × 120
        store.addEntry(projectId: website, taskId: nil, notes: "Build", seconds: 5400, on: today)         // 1.5h × 100
        store.addEntry(projectId: website, taskId: meetings, notes: "Standup", seconds: 1800, on: today)  // non-billable task
        store.addEntry(projectId: internalTools, taskId: design, notes: "Logo", seconds: 3600, on: today) // non-billable project
        store.addEntry(projectId: website, taskId: nil, notes: "Old", seconds: 3600,
                       on: calendar.date(byAdding: .month, value: -1, to: today)!)
    }

    var week: (start: Date, end: Date) {
        ReportPeriod.thisWeek.days(today: store.today, calendar: calendar, firstTrackedDay: nil)!
    }

    @Test func billingUsesTaskThenProjectThenDefaultRate() {
        let report = store.report(from: week.start, to: week.end, defaultRate: 50)
        #expect(report.lines.count == 4)
        #expect(report.totalSeconds == 18000.0)
        #expect(report.billableSeconds == 12600.0)
        #expect(report.amount == 390.0) // 2 × 120 + 1.5 × 100
        let logo = report.lines.first { $0.entry.notes == "Logo" }
        #expect(logo?.billable == false)
        #expect(logo?.amount == 0.0)
        #expect(!report.hasUnpricedBillableTime)

        var site = store.project(website)!
        site.hourlyRate = nil
        store.updateProject(site)
        let fallback = store.report(from: week.start, to: week.end, defaultRate: 50)
        #expect(fallback.amount == 315.0) // 2 × 120 + 1.5 × 50
        #expect(store.report(from: week.start, to: week.end).hasUnpricedBillableTime)
    }

    @Test func filtersNarrowTheReport() {
        var filter = ReportFilter()
        filter.clientId = acme
        #expect(store.report(from: week.start, to: week.end, filter: filter).lines.count == 3)
        filter = ReportFilter(taskId: design)
        #expect(store.report(from: week.start, to: week.end, filter: filter).lines.count == 2)
        filter = ReportFilter(billable: .nonBillable)
        #expect(store.report(from: week.start, to: week.end, filter: filter).lines.map(\.entry.notes).sorted() == ["Logo", "Standup"])
        filter = ReportFilter(projectId: website, billable: .billable)
        #expect(store.report(from: week.start, to: week.end, filter: filter).totalSeconds == 12600.0)
    }

    @Test func groupsAndRunningTime() {
        store.startTimer(projectId: internalTools, taskId: nil, notes: "")
        clock.advance(minutes: 10)
        store.heartbeat()
        let report = store.report(from: week.start, to: week.end, defaultRate: 50)
        let projects = report.groups(by: .projects, calendar: calendar)
        #expect(projects.map(\.title) == ["Website", "Internal"])
        #expect(projects.map(\.seconds) == [14400, 4200])
        #expect(projects.first?.amount == 390.0)

        let clients = report.groups(by: .clients, calendar: calendar)
        #expect(clients.map(\.title) == ["Acme", "No client"])
        let tasks = report.groups(by: .tasks, calendar: calendar)
        #expect(tasks.map(\.title) == ["Design", "No task", "Meetings"])
        let days = report.groups(by: .days, calendar: calendar)
        #expect(days.map(\.id) == ["2026-11-30", "2026-12-03"])
    }

    @Test func weekAndSummaryAmounts() {
        #expect(store.weekAmount(defaultRate: 50) == 390.0)
        let amounts = store.summaryAmounts(defaultRate: 50)
        #expect(amounts == TimeSummary(today: 150, yesterday: 0, week: 390, month: 150)) // Monday was in November

        store.startTimer(projectId: website, taskId: nil, notes: "")
        clock.advance(minutes: 30)
        store.heartbeat()
        #expect(store.weekAmount(defaultRate: 50) == 440.0) // + 0.5h × 100, running time included
        #expect(store.todayAmount(defaultRate: 50) == 200.0) // the menu bar's amount, running time included
        store.selectedDay = calendar.date(byAdding: .day, value: -7, to: store.today)!
        #expect(store.weekAmount(defaultRate: 50) == 0.0)
    }

    @MainActor @Test func menuBarText() {
        let money = MoneyText.format(450.4, currency: "USD", wholeUnits: true) // "$450" or "US$450", by locale
        #expect(MenuBarLabel.text(seconds: 8106, amount: 450.4, currency: "USD") == "2:15:06 · \(money)")
        #expect(MenuBarLabel.text(seconds: 8106, amount: 0, currency: "USD") == "2:15:06")
    }

    @Test func periodsCoverTheRightDays() {
        func keys(_ period: ReportPeriod) -> [String] {
            let days = period.days(today: store.today, calendar: calendar, firstTrackedDay: store.firstTrackedDay)!
            return [DayKey.string(days.start, calendar: calendar), DayKey.string(days.end, calendar: calendar)]
        }
        #expect(keys(.today) == ["2026-12-03", "2026-12-03"])
        #expect(keys(.yesterday) == ["2026-12-02", "2026-12-02"])
        #expect(keys(.thisWeek) == ["2026-11-30", "2026-12-06"])
        #expect(keys(.lastWeek) == ["2026-11-23", "2026-11-29"])
        #expect(keys(.thisMonth) == ["2026-12-01", "2026-12-31"])
        #expect(keys(.lastMonth) == ["2026-11-01", "2026-11-30"])
        #expect(keys(.thisYear) == ["2026-01-01", "2026-12-31"])
        #expect(keys(.allTime) == ["2026-11-03", "2026-12-03"])
        #expect(ReportPeriod.custom.days(today: store.today, calendar: calendar, firstTrackedDay: nil) == nil)
    }
}

@Suite struct CSVExportTests {
    @Test func escapesFieldsPerRFC4180() {
        #expect(CSVExport.field("plain") == "plain")
        #expect(CSVExport.field("a,b") == "\"a,b\"")
        #expect(CSVExport.field("say \"hi\"") == "\"say \"\"hi\"\"\"")
        #expect(CSVExport.field("two\nlines") == "\"two\nlines\"")
        #expect(CSVExport.text("=SUM(A1)") == "'=SUM(A1)")
        #expect(CSVExport.text("-fix") == "'-fix")
        #expect(CSVExport.text("fine") == "fine")
        #expect(CSVExport.number(1.005 * 1000) == "1005.00")
        #expect(CSVExport.number(0.125) == "0.12" || CSVExport.number(0.125) == "0.13")
    }

    @MainActor
    @Test func exportsOneRowPerEntry() throws {
        let store = try Store(databasePath: ":memory:")
        let project = try #require(store.addProject(name: "Site, v2", clientId: nil))
        var priced = try #require(store.project(project))
        priced.hourlyRate = 80
        store.updateProject(priced)
        let start = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: store.today)!
        store.addEntry(projectId: project, taskId: nil, notes: "Said \"ok\"\nthen left", seconds: 5400, on: store.today,
                       times: ClockRange(start: start, end: start.addingTimeInterval(5400)))
        let report = store.report(from: store.today, to: store.today)
        let csv = CSVExport.csv(report, currency: "EUR")
        let lines = csv.components(separatedBy: "\r\n")
        #expect(lines.first == CSVExport.header.joined(separator: ","))
        #expect(lines.count == 3) // header, row, trailing empty
        let today = DayKey.string(store.today)
        #expect(lines[1] == "\(today),,\"Site, v2\",,\"Said \"\"ok\"\"\nthen left\",09:00,10:30,1.50,1:30:00,Yes,80.00,120.00,EUR")
        #expect(CSVExport.suggestedFileName(for: report) == "Cosecha \(today).csv")
    }
}

@MainActor
@Suite struct BackupTests {
    @Test func backupIsAReadableCopyAndOldOnesArePruned() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cosecha-backups-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let dbPath = folder.appendingPathComponent("source.sqlite").path
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = try Store(databasePath: dbPath)
        let project = try #require(store.addProject(name: "Kept", clientId: nil))
        store.addEntry(projectId: project, taskId: nil, notes: "", seconds: 60, on: store.today)

        let backupFolder = folder.appendingPathComponent("Backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupFolder, withIntermediateDirectories: true)
        let unrelated = backupFolder.appendingPathComponent("notes.txt")
        try "mine".write(to: unrelated, atomically: true, encoding: .utf8)

        let base = Date(timeIntervalSince1970: 1_790_000_000)
        var urls: [URL] = []
        for day in 0..<5 {
            urls.append(try BackupManager.backup(store: store, to: backupFolder, keep: 3, now: base + Double(day) * 86400))
        }
        // Same second twice doesn't overwrite.
        let twin = try BackupManager.backup(store: store, to: backupFolder, keep: 10, now: base + 4 * 86400)
        #expect(twin != urls.last)

        let kept = BackupManager.backups(in: backupFolder).map(\.lastPathComponent)
        #expect(kept == [twin, urls[4], urls[3], urls[2]].map(\.lastPathComponent))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))

        let copy = try Store(databasePath: urls[4].path)
        #expect(copy.projects.map(\.name) == ["Kept"])
        #expect(copy.entries.first?.seconds == 60.0)

        try BackupManager.prune(backupFolder, keep: 1)
        #expect(BackupManager.backups(in: backupFolder).count == 1)
    }

    @Test func billingAndBackupSettingsPersist() throws {
        let suite = "cosecha-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettings(defaults: defaults)
        #expect(settings.backupsEnabled)
        #expect(settings.backupsToKeep == 14)
        #expect(settings.defaultHourlyRate == nil)
        settings.currencyCode = "EUR"
        settings.defaultHourlyRate = 75
        settings.backupLocation = .iCloudDrive
        settings.backupsToKeep = 30
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.currencyCode == "EUR")
        #expect(reloaded.defaultHourlyRate == 75.0)
        #expect(reloaded.backupLocation == .iCloudDrive)
        #expect(reloaded.backupsToKeep == 30)
        reloaded.defaultHourlyRate = nil
        #expect(AppSettings(defaults: defaults).defaultHourlyRate == nil)
    }

    @Test func rateFieldParsing() {
        #expect(RateField.parse("") == .some(nil))
        #expect(RateField.parse("85") == .some(85))
        #expect(RateField.parse("85,5") == .some(85.5))
        #expect(RateField.parse("-3") == nil)
        #expect(RateField.parse("abc") == nil)
        #expect(RateField.format(85) == "85")
        #expect(RateField.format(85.5) == "85.50")
    }
}

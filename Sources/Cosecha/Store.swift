import Foundation
import Observation

/// App state backed by SQLite. Like Harvest, at most one timer runs at a time:
/// starting a timer stops whichever one is running.
@MainActor
@Observable
final class Store {
    private(set) var clients: [Client] = []
    private(set) var projects: [Project] = []
    private(set) var tasks: [TaskItem] = []
    private(set) var entries: [TimeEntry] = []
    private(set) var running: TimeEntry?
    private(set) var now: Date
    private(set) var lastUsedProjectId: Int64?
    var lastError: String?
    /// Why the timer last stopped by itself; cleared when a timer starts or on dismiss.
    var autoStopNotice: AutoStopNotice?

    var autoStopSettings: AutoStopSettings {
        didSet {
            if let defaults { autoStopSettings.save(to: defaults) }
            applyScheduledStop()
        }
    }

    var selectedDay: Date {
        didSet {
            let normalized = calendar.startOfDay(for: selectedDay)
            if normalized != selectedDay { selectedDay = normalized; return }
            reloadDay()
        }
    }

    let databasePath: String
    @ObservationIgnored private let db: Database
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var lastSeenToday: Date
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var lastHeartbeat: Date = .distantPast
    private var weekStoredSeconds: Double = 0
    private var projectsById: [Int64: Project] = [:]
    private var clientsById: [Int64: Client] = [:]
    private var tasksById: [Int64: TaskItem] = [:]

    /// `defaults: nil` keeps auto-stop settings in memory only (tests).
    init(databasePath: String, clock: @escaping () -> Date = Date.init, calendar: Calendar = .current,
         defaults: UserDefaults? = nil) throws {
        self.databasePath = databasePath
        self.db = try Database(path: databasePath)
        self.clock = clock
        self.calendar = calendar
        self.defaults = defaults
        self.autoStopSettings = defaults.map(AutoStopSettings.init(defaults:)) ?? AutoStopSettings()
        let now = clock()
        self.now = now
        self.selectedDay = calendar.startOfDay(for: now)
        self.lastSeenToday = calendar.startOfDay(for: now)
        reloadAll()
    }

    static func makeDefault() -> Store {
        let path: String
        if let override = ProcessInfo.processInfo.environment["COSECHA_DB"], !override.isEmpty {
            path = override
        } else {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Cosecha", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            path = dir.appendingPathComponent("cosecha.sqlite").path
        }
        do {
            return try Store(databasePath: path, defaults: .standard)
        } catch {
            fatalError("Cosecha could not open its database: \(error.localizedDescription)")
        }
    }

    // MARK: - Derived values

    var today: Date { calendar.startOfDay(for: clock()) }
    var isSelectedDayToday: Bool { selectedDay == today }

    var activeProjects: [Project] { projects.filter { !$0.archived } }

    var dayTotal: Double { entries.reduce(0) { $0 + $1.total(at: now) } }

    var weekTotal: Double {
        var total = weekStoredSeconds
        if let running, let start = running.timerStartedAt, weekKeys.contains(running.spentDate) {
            total += max(0, now.timeIntervalSince(start))
        }
        return total
    }

    func project(_ id: Int64?) -> Project? { id.flatMap { projectsById[$0] } }
    func client(_ id: Int64?) -> Client? { id.flatMap { clientsById[$0] } }
    func task(_ id: Int64?) -> TaskItem? { id.flatMap { tasksById[$0] } }

    /// Active projects grouped by client for pickers; `including` keeps an archived
    /// project visible when editing an entry that already uses it.
    func projectGroups(including extraId: Int64? = nil) -> [ProjectGroup] {
        let visible = projects.filter { !$0.archived || $0.id == extraId }
        let grouped = Dictionary(grouping: visible) { $0.clientId }
        var groups: [ProjectGroup] = []
        if let loose = grouped[nil] {
            groups.append(ProjectGroup(id: "none", title: "No client", projects: loose))
        }
        for client in clients {
            if let projects = grouped[client.id] {
                groups.append(ProjectGroup(id: "client-\(client.id)", title: client.name, projects: projects))
            }
        }
        return groups
    }

    func taskOptions(including extraId: Int64? = nil) -> [TaskItem] {
        tasks.filter { !$0.archived || $0.id == extraId }
    }

    // MARK: - Navigation

    func shiftDay(by days: Int) {
        if let day = calendar.date(byAdding: .day, value: days, to: selectedDay) { selectedDay = day }
    }

    func goToToday() { selectedDay = today }

    /// Called when the popover opens: follow the calendar across midnight and refresh.
    func popoverOpened() {
        let today = self.today
        if today != lastSeenToday {
            if selectedDay == lastSeenToday { selectedDay = today }
            lastSeenToday = today
        }
        reloadAll()
    }

    // MARK: - Timers and entries

    func startTimer(projectId: Int64, taskId: Int64?, notes: String) {
        perform {
            let now = clock().timeIntervalSince1970
            try db.transaction {
                try stopRunningTimers(at: now)
                try db.run(
                    """
                    INSERT INTO time_entries (project_id, task_id, notes, spent_date, seconds, timer_started_at, timer_alive_at, created_at, updated_at)
                    VALUES (?, ?, ?, ?, 0, ?, ?, ?, ?)
                    """,
                    [.int(projectId), .optional(taskId), .text(notes.trimmed), .text(DayKey.string(today, calendar: calendar)),
                     .double(now), .double(now), .double(now), .double(now)]
                )
            }
            autoStopNotice = nil
            if selectedDay != today { selectedDay = today }
        }
    }

    func addEntry(projectId: Int64, taskId: Int64?, notes: String, seconds: Double, on day: Date) {
        perform {
            let now = clock().timeIntervalSince1970
            try db.run(
                """
                INSERT INTO time_entries (project_id, task_id, notes, spent_date, seconds, timer_started_at, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, NULL, ?, ?)
                """,
                [.int(projectId), .optional(taskId), .text(notes.trimmed), .text(DayKey.string(day, calendar: calendar)),
                 .double(seconds), .double(now), .double(now)]
            )
        }
    }

    /// Restarts an entry. Entries from other days aren't extended; like Harvest,
    /// a new entry with the same project, task and notes is started today instead.
    func resume(_ entry: TimeEntry) {
        guard entry.spentDate == DayKey.string(today, calendar: calendar) else {
            startTimer(projectId: entry.projectId, taskId: entry.taskId, notes: entry.notes)
            return
        }
        perform {
            let now = clock().timeIntervalSince1970
            try db.transaction {
                try stopRunningTimers(at: now)
                try db.run(
                    "UPDATE time_entries SET timer_started_at = ?, timer_alive_at = ?, updated_at = ? WHERE id = ?",
                    [.double(now), .double(now), .double(now), .int(entry.id)]
                )
            }
            autoStopNotice = nil
        }
    }

    func stop(_ entry: TimeEntry) {
        perform {
            let now = clock().timeIntervalSince1970
            try db.run(
                """
                UPDATE time_entries
                SET seconds = seconds + MAX(0, ? - timer_started_at), timer_started_at = NULL, timer_alive_at = NULL, updated_at = ?
                WHERE id = ? AND timer_started_at IS NOT NULL
                """,
                [.double(now), .double(now), .int(entry.id)]
            )
        }
    }

    func stopRunning() {
        if let running { stop(running) }
    }

    /// `seconds == nil` leaves the tracked time untouched. Setting the time on a
    /// running entry keeps the timer going from the new value.
    func update(_ entry: TimeEntry, projectId: Int64, taskId: Int64?, notes: String, seconds: Double?) {
        perform {
            let now = clock().timeIntervalSince1970
            try db.run(
                "UPDATE time_entries SET project_id = ?, task_id = ?, notes = ?, updated_at = ? WHERE id = ?",
                [.int(projectId), .optional(taskId), .text(notes.trimmed), .double(now), .int(entry.id)]
            )
            if let seconds {
                try db.run(
                    """
                    UPDATE time_entries
                    SET seconds = ?, timer_started_at = CASE WHEN timer_started_at IS NULL THEN NULL ELSE ? END
                    WHERE id = ?
                    """,
                    [.double(seconds), .double(now), .int(entry.id)]
                )
            }
        }
    }

    func delete(_ entry: TimeEntry) {
        perform { try db.run("DELETE FROM time_entries WHERE id = ?", [.int(entry.id)]) }
    }

    /// Stops every running timer, counting time up to `time` (never below zero).
    private func stopRunningTimers(at time: Double) throws {
        try db.run(
            """
            UPDATE time_entries
            SET seconds = seconds + MAX(0, ? - timer_started_at), timer_started_at = NULL, timer_alive_at = NULL, updated_at = ?
            WHERE timer_started_at IS NOT NULL
            """,
            [.double(time), .double(clock().timeIntervalSince1970)]
        )
    }

    // MARK: - Auto-stop

    func handle(_ event: SystemEvent) {
        let settings = autoStopSettings
        switch event {
        case .launched:
            applyScheduledStop()
            if settings.onQuit { stopTimerLeftByUnexpectedQuit() }
        case .didWake:
            applyScheduledStop()
            now = clock()
        case .willSleep:
            if settings.onSleep { autoStop(at: clock(), reason: .sleep) }
        case .screenLocked:
            if settings.onScreenLock { autoStop(at: clock(), reason: .screenLock) }
        case .willPowerOff:
            if settings.onQuit { autoStop(at: clock(), reason: .shutdown) }
        case .willQuit:
            if settings.onQuit { autoStop(at: clock(), reason: .quit) }
        }
    }

    /// Runs every second while a timer is running: refreshes `now`, persists the
    /// heartbeat every 30 s and enforces the daily stop time.
    func heartbeat() {
        now = clock()
        guard running != nil else { return }
        if now.timeIntervalSince(lastHeartbeat) >= Self.heartbeatInterval {
            lastHeartbeat = now
            _ = try? db.run("UPDATE time_entries SET timer_alive_at = ? WHERE timer_started_at IS NOT NULL",
                        [.double(now.timeIntervalSince1970)])
        }
        applyScheduledStop()
    }

    /// The most recent daily stop time at or before `date`, if that option is on.
    func latestScheduledStop(atOrBefore date: Date) -> Date? {
        let settings = autoStopSettings
        guard settings.atTimeEnabled,
              var cutoff = calendar.date(bySettingHour: settings.atMinuteOfDay / 60, minute: settings.atMinuteOfDay % 60,
                                         second: 0, of: date) else { return nil }
        if cutoff > date, let previous = calendar.date(byAdding: .day, value: -1, to: cutoff) { cutoff = previous }
        return cutoff
    }

    private func applyScheduledStop() {
        guard let start = running?.timerStartedAt, let cutoff = latestScheduledStop(atOrBefore: clock()),
              start < cutoff else { return }
        autoStop(at: cutoff, reason: .scheduled)
    }

    /// With "stop when Cosecha quits" on, a timer still running at launch means the app
    /// died without quitting (crash, force quit, power loss): stop it at its last heartbeat.
    /// A fresh heartbeat (quick relaunch) or a timer from before heartbeats existed is left alone.
    private func stopTimerLeftByUnexpectedQuit() {
        guard let running, let start = running.timerStartedAt,
              let alive = try? db.query("SELECT timer_alive_at FROM time_entries WHERE id = ?", [.int(running.id)], {
                  $0.optionalDouble(0)
              }).first.flatMap({ $0 }) else { return }
        let aliveAt = max(Date(timeIntervalSince1970: alive), start)
        guard clock().timeIntervalSince(aliveAt) > Self.staleHeartbeat else { return }
        autoStop(at: aliveAt, reason: .unexpectedQuit)
    }

    private func autoStop(at date: Date, reason: AutoStopReason) {
        guard let running else { return }
        perform { try stopRunningTimers(at: date.timeIntervalSince1970) }
        autoStopNotice = AutoStopNotice(entryId: running.id, reason: reason, stoppedAt: date)
    }

    private static let heartbeatInterval: TimeInterval = 30
    /// Comfortably above the heartbeat interval so App Nap timer coalescing can't trip it.
    private static let staleHeartbeat: TimeInterval = 120

    // MARK: - Projects, tasks, clients

    @discardableResult
    func addProject(name: String, clientId: Int64?) -> Int64? {
        let name = name.trimmed
        guard !name.isEmpty else { return nil }
        var id: Int64?
        perform {
            let color = Palette.colors[projects.count % Palette.colors.count]
            id = try db.run(
                "INSERT INTO projects (client_id, name, color, created_at) VALUES (?, ?, ?, ?)",
                [.optional(clientId), .text(name), .text(color), .double(clock().timeIntervalSince1970)]
            )
        }
        return id
    }

    func updateProject(_ project: Project) {
        let name = project.name.trimmed
        guard !name.isEmpty else { return }
        perform {
            try db.run(
                "UPDATE projects SET client_id = ?, name = ?, color = ?, archived = ? WHERE id = ?",
                [.optional(project.clientId), .text(name), .text(project.colorHex), .int(project.archived ? 1 : 0), .int(project.id)]
            )
        }
    }

    func addTask(name: String) {
        let name = name.trimmed
        guard !name.isEmpty else { return }
        perform { try db.run("INSERT INTO tasks (name) VALUES (?)", [.text(name)]) }
    }

    func updateTask(_ task: TaskItem) {
        let name = task.name.trimmed
        guard !name.isEmpty else { return }
        perform {
            try db.run("UPDATE tasks SET name = ?, archived = ? WHERE id = ?",
                       [.text(name), .int(task.archived ? 1 : 0), .int(task.id)])
        }
    }

    func addClient(name: String) {
        let name = name.trimmed
        guard !name.isEmpty else { return }
        perform { try db.run("INSERT INTO clients (name) VALUES (?)", [.text(name)]) }
    }

    func updateClient(_ client: Client) {
        let name = client.name.trimmed
        guard !name.isEmpty else { return }
        perform {
            try db.run("UPDATE clients SET name = ?, archived = ? WHERE id = ?",
                       [.text(name), .int(client.archived ? 1 : 0), .int(client.id)])
        }
    }

    // MARK: - Loading

    private func perform(_ body: () throws -> Void) {
        do {
            try body()
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
        reloadAll()
    }

    func reloadAll() {
        do {
            clients = try db.query("SELECT id, name, archived FROM clients ORDER BY name COLLATE NOCASE") {
                Client(id: $0.int(0), name: $0.string(1), archived: $0.bool(2))
            }
            projects = try db.query("SELECT id, client_id, name, color, archived FROM projects ORDER BY name COLLATE NOCASE") {
                Project(id: $0.int(0), clientId: $0.optionalInt(1), name: $0.string(2), colorHex: $0.string(3), archived: $0.bool(4))
            }
            tasks = try db.query("SELECT id, name, archived FROM tasks ORDER BY name COLLATE NOCASE") {
                TaskItem(id: $0.int(0), name: $0.string(1), archived: $0.bool(2))
            }
            clientsById = Dictionary(uniqueKeysWithValues: clients.map { ($0.id, $0) })
            projectsById = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
            tasksById = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
            running = try db.query(Self.entrySelect + " WHERE timer_started_at IS NOT NULL ORDER BY timer_started_at DESC LIMIT 1", [], Self.entry).first
            lastUsedProjectId = try db.query("SELECT project_id FROM time_entries ORDER BY updated_at DESC LIMIT 1") { $0.int(0) }.first
        } catch {
            lastError = error.localizedDescription
        }
        reloadDay()
        now = clock()
        updateTicker()
    }

    private func reloadDay() {
        do {
            entries = try db.query(Self.entrySelect + " WHERE spent_date = ? ORDER BY created_at, id",
                                   [.text(DayKey.string(selectedDay, calendar: calendar))], Self.entry)
            let keys = weekKeys.sorted()
            weekStoredSeconds = try db.query(
                "SELECT COALESCE(SUM(seconds), 0) FROM time_entries WHERE spent_date BETWEEN ? AND ?",
                [.text(keys.first ?? ""), .text(keys.last ?? "")]
            ) { $0.double(0) }.first ?? 0
        } catch {
            lastError = error.localizedDescription
        }
    }

    private var weekKeys: Set<String> {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: selectedDay)?.start else { return [] }
        return Set((0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }.map { DayKey.string($0, calendar: calendar) })
    }

    private func updateTicker() {
        if running == nil {
            ticker?.invalidate()
            ticker = nil
        } else if ticker == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.heartbeat() }
            }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            ticker = timer
        }
    }

    private static let entrySelect =
        "SELECT id, project_id, task_id, notes, spent_date, seconds, timer_started_at FROM time_entries"

    private static func entry(_ row: Row) -> TimeEntry {
        TimeEntry(
            id: row.int(0),
            projectId: row.int(1),
            taskId: row.optionalInt(2),
            notes: row.string(3),
            spentDate: row.string(4),
            seconds: row.double(5),
            timerStartedAt: row.optionalDouble(6).map { Date(timeIntervalSince1970: $0) }
        )
    }
}

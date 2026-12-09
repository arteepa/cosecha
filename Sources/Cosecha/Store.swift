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
    private(set) var favorites: [Favorite] = []
    var lastError: String?
    /// An event (sleep, lock, quit, daily time) waiting for you to come back and decide
    /// what to do with the time since. The timer keeps running meanwhile.
    private(set) var pendingInterruption: PendingInterruption? {
        didSet { saveInterruptionState() }
    }
    /// The interruption whose window is open, if any.
    private(set) var interruptionPrompt: IdleEvent?
    /// Called when an interruption's window should open (wired by `AppController`).
    @ObservationIgnored var onInterruptionPrompt: ((IdleEvent) -> Void)?
    /// When the last keyboard or mouse input happened, if it was long enough ago to count
    /// as idle. Lets a sleep or lock that follows idle time count from the last input.
    @ObservationIgnored var idleSince: () -> Date? = { nil }

    var autoStopSettings: AutoStopSettings {
        didSet {
            if let defaults { autoStopSettings.save(to: defaults) }
            // A daily time switched on or moved only applies from now on.
            if autoStopSettings.atTimeEnabled != oldValue.atTimeEnabled || autoStopSettings.atMinuteOfDay != oldValue.atMinuteOfDay {
                lastHandledScheduledStop = latestScheduledStop(atOrBefore: clock())
            }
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
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var lastSeenToday: Date
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var lastHeartbeat: Date = .distantPast
    @ObservationIgnored private var isScreenLocked = false
    /// The daily time already asked about (or that didn't apply), so it's asked once.
    @ObservationIgnored private var lastHandledScheduledStop: Date? {
        didSet { saveInterruptionState() }
    }
    private var weekStoredByDay: [String: Double] = [:]
    private var summaryStored = TimeSummary()
    /// Entries per project over the last 90 days, for "most used first" in the picker.
    private var projectUsage: [Int64: Int] = [:]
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
        if let data = defaults?.data(forKey: Self.pendingKey) {
            self.pendingInterruption = try? JSONDecoder().decode(PendingInterruption.self, from: data)
        }
        self.lastHandledScheduledStop = defaults?.object(forKey: Self.scheduledHandledKey) as? Date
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

    var weekTotal: Double { weekDays.reduce(0) { $0 + $1.total } }

    /// The seven days of the selected day's week, with live totals.
    var weekDays: [DayTotal] {
        weekDates.map { date in
            let key = DayKey.string(date, calendar: calendar)
            return DayTotal(date: date, key: key, total: (weekStoredByDay[key] ?? 0) + liveSeconds(onKeysFrom: key, to: key))
        }
    }

    /// Totals for today, yesterday, this week and this month (always relative to today).
    var summary: TimeSummary {
        let ranges = summaryRanges
        var result = summaryStored
        result.today += liveSeconds(onKeysFrom: ranges[0].0, to: ranges[0].1)
        result.yesterday += liveSeconds(onKeysFrom: ranges[1].0, to: ranges[1].1)
        result.week += liveSeconds(onKeysFrom: ranges[2].0, to: ranges[2].1)
        result.month += liveSeconds(onKeysFrom: ranges[3].0, to: ranges[3].1)
        return result
    }

    /// Running time not yet stored in `seconds`, if the running entry's day is in the range.
    private func liveSeconds(onKeysFrom first: String, to last: String) -> Double {
        guard let running, let start = running.timerStartedAt,
              running.spentDate >= first, running.spentDate <= last else { return 0 }
        return max(0, now.timeIntervalSince(start))
    }

    /// Favorites whose project is still active.
    var visibleFavorites: [Favorite] {
        favorites.filter { project($0.projectId)?.archived == false }
    }

    func isFavorite(projectId: Int64, taskId: Int64?) -> Bool {
        favorites.contains { $0.projectId == projectId && $0.taskId == taskId }
    }

    /// Most-used active projects (last 90 days), for the top of the project picker.
    func frequentProjects(limit: Int = 5) -> [Project] {
        Array(activeProjects.filter { (projectUsage[$0.id] ?? 0) > 0 }.sorted(by: byUsage).prefix(limit))
    }

    /// Projects whose name or client matches `query`, most used first.
    func searchProjects(_ query: String, including extraId: Int64? = nil) -> [Project] {
        let query = query.trimmed
        let visible = projects.filter { !$0.archived || $0.id == extraId }
        guard !query.isEmpty else { return visible.sorted(by: byUsage) }
        return visible.filter { project in
            project.name.localizedCaseInsensitiveContains(query)
                || (client(project.clientId)?.name.localizedCaseInsensitiveContains(query) ?? false)
        }
        .sorted(by: byUsage)
    }

    private func byUsage(_ a: Project, _ b: Project) -> Bool {
        let ua = projectUsage[a.id] ?? 0, ub = projectUsage[b.id] ?? 0
        if ua != ub { return ua > ub }
        return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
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

    /// Called when the popover opens: always start on today, whatever day was being
    /// browsed last time, follow the calendar across midnight and refresh.
    func popoverOpened() {
        followCalendar()
        if selectedDay != today { selectedDay = today }
        reloadAll()
    }

    /// If the date changed since we last looked, move the selection along with it
    /// (when it was on the old today) and recompute the totals, so the menu bar stops
    /// showing yesterday's hours without waiting for the popover to open.
    func followCalendarIfDayChanged() {
        now = clock()
        if followCalendar() { reloadAll() }
    }

    @discardableResult
    private func followCalendar() -> Bool {
        let today = self.today
        guard today != lastSeenToday else { return false }
        if selectedDay == lastSeenToday { selectedDay = today }
        lastSeenToday = today
        return true
    }

    // MARK: - Timers and entries

    func startTimer(projectId: Int64, taskId: Int64?, notes: String) {
        perform {
            let now = clock().timeIntervalSince1970
            try db.transaction {
                try stopRunningTimers(at: now)
                try db.run(
                    """
                    INSERT INTO time_entries (project_id, task_id, notes, spent_date, seconds, timer_started_at, timer_alive_at, started_at, created_at, updated_at)
                    VALUES (?, ?, ?, ?, 0, ?, ?, ?, ?, ?)
                    """,
                    [.int(projectId), .optional(taskId), .text(notes.trimmed), .text(DayKey.string(today, calendar: calendar)),
                     .double(now), .double(now), .double(now), .double(now), .double(now)]
                )
            }
            if selectedDay != today { selectedDay = today }
        }
    }

    func addEntry(projectId: Int64, taskId: Int64?, notes: String, seconds: Double, on day: Date,
                  times: ClockRange = ClockRange()) {
        perform {
            let now = clock().timeIntervalSince1970
            try db.run(
                """
                INSERT INTO time_entries (project_id, task_id, notes, spent_date, seconds, timer_started_at, started_at, ended_at, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, NULL, ?, ?, ?, ?)
                """,
                [.int(projectId), .optional(taskId), .text(notes.trimmed), .text(DayKey.string(day, calendar: calendar)),
                 .double(seconds), .optional(times.start?.timeIntervalSince1970), .optional(times.end?.timeIntervalSince1970),
                 .double(now), .double(now)]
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
                    """
                    UPDATE time_entries
                    SET timer_started_at = ?, timer_alive_at = ?, started_at = COALESCE(started_at, ?), ended_at = NULL, updated_at = ?
                    WHERE id = ?
                    """,
                    [.double(now), .double(now), .double(now), .double(now), .int(entry.id)]
                )
            }
        }
    }

    func stop(_ entry: TimeEntry) {
        perform {
            let now = clock().timeIntervalSince1970
            try db.run(
                """
                UPDATE time_entries
                SET seconds = seconds + MAX(0, ? - timer_started_at), timer_started_at = NULL, timer_alive_at = NULL,
                    ended_at = ?, updated_at = ?
                WHERE id = ? AND timer_started_at IS NOT NULL
                """,
                [.double(now), .double(now), .double(now), .int(entry.id)]
            )
        }
    }

    func stopRunning() {
        if let running { stop(running) }
    }

    /// `seconds == nil` leaves the tracked time untouched. Setting the time on a
    /// running entry keeps the timer going from the new value.
    /// `times` replaces the wall-clock start/end when given (the end is ignored while running).
    func update(_ entry: TimeEntry, projectId: Int64, taskId: Int64?, notes: String, seconds: Double?,
                times: ClockRange? = nil) {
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
            if let times {
                try db.run(
                    """
                    UPDATE time_entries
                    SET started_at = ?, ended_at = CASE WHEN timer_started_at IS NULL THEN ? ELSE NULL END
                    WHERE id = ?
                    """,
                    [.optional(times.start?.timeIntervalSince1970), .optional(times.end?.timeIntervalSince1970), .int(entry.id)]
                )
            }
        }
    }

    func delete(_ entry: TimeEntry) {
        perform { try db.run("DELETE FROM time_entries WHERE id = ?", [.int(entry.id)]) }
    }

    func entry(id: Int64) -> TimeEntry? {
        if running?.id == id { return running }
        if let entry = entries.first(where: { $0.id == id }) { return entry }
        return try? db.query(Self.entrySelect + " WHERE id = ?", [.int(id)], Self.entry).first
    }

    /// Global shortcut: stop the running timer, or restart the most recently used entry.
    func toggleLastTimer() {
        if let running {
            stop(running)
        } else if let last = try? db.query(Self.entrySelect + " ORDER BY updated_at DESC, id DESC LIMIT 1", [], Self.entry).first {
            resume(last)
        }
    }

    // MARK: - Idle time

    /// Takes the idle stretch out of the running entry. `stop: true` stops the timer at the
    /// moment idle time began; otherwise the timer keeps going without the idle time.
    /// Does nothing (returns false) if that timer was stopped or restarted in the meantime.
    @discardableResult
    func removeIdleTime(_ event: IdleEvent, stop: Bool) -> Bool {
        var changed = false
        perform {
            let now = clock().timeIntervalSince1970
            let idleStart = event.idleStart.timeIntervalSince1970
            if stop {
                try db.run(
                    """
                    UPDATE time_entries
                    SET seconds = seconds + MAX(0, ? - timer_started_at), timer_started_at = NULL, timer_alive_at = NULL,
                        ended_at = ?, updated_at = ?
                    WHERE id = ? AND timer_started_at IS NOT NULL AND timer_started_at <= ?
                    """,
                    [.double(idleStart), .double(idleStart), .double(now), .int(event.entryId), .double(idleStart)]
                )
            } else {
                try db.run(
                    """
                    UPDATE time_entries SET timer_started_at = timer_started_at + ?, updated_at = ?
                    WHERE id = ? AND timer_started_at IS NOT NULL AND timer_started_at <= ?
                    """,
                    [.double(event.duration), .double(now), .int(event.entryId), .double(idleStart)]
                )
            }
            changed = db.changes > 0
        }
        return changed
    }

    /// Harvest's "Add idle time as a new entry": the running timer keeps going without the
    /// idle stretch, which becomes a stopped entry of its own on the day it started.
    func moveIdleTimeToNewEntry(_ event: IdleEvent, projectId: Int64, taskId: Int64?, notes: String) {
        guard removeIdleTime(event, stop: false) else { return }
        addEntry(projectId: projectId, taskId: taskId, notes: notes, seconds: event.duration,
                 on: calendar.startOfDay(for: event.idleStart), times: ClockRange(start: event.idleStart, end: event.idleEnd))
    }

    /// Stops every running timer, counting time up to `time` (never below zero).
    private func stopRunningTimers(at time: Double) throws {
        try db.run(
            """
            UPDATE time_entries
            SET seconds = seconds + MAX(0, ? - timer_started_at), timer_started_at = NULL, timer_alive_at = NULL,
                ended_at = MAX(?, timer_started_at), updated_at = ?
            WHERE timer_started_at IS NOT NULL
            """,
            [.double(time), .double(time), .double(clock().timeIntervalSince1970)]
        )
    }

    // MARK: - Time away

    func handle(_ event: SystemEvent) {
        let settings = autoStopSettings
        switch event {
        case .launched:
            if pendingInterruption == nil, settings.onQuit { noteUnexpectedQuit() }
            noteScheduledStop()
            presentInterruptionIfBack()
        case .didWake:
            followCalendarIfDayChanged()
            noteScheduledStop()
            presentInterruptionIfBack()
        case .screenUnlocked:
            isScreenLocked = false
            noteScheduledStop()
            presentInterruptionIfBack()
        case .dayChanged:
            followCalendarIfDayChanged()
        case .willSleep:
            if settings.onSleep { noteInterruption(.sleep, at: idleSince() ?? clock()) }
        case .screenLocked:
            isScreenLocked = true
            if settings.onScreenLock { noteInterruption(.screenLock, at: idleSince() ?? clock()) }
        case .willPowerOff:
            if settings.onQuit { noteInterruption(.shutdown, at: clock()) }
            defaults?.synchronize()
        case .willQuit:
            if settings.onQuit { noteInterruption(.quit, at: clock()) }
            defaults?.synchronize()
        }
    }

    /// Runs every second while a timer is running: refreshes `now`, persists the
    /// heartbeat every 30 s and asks once the daily time passes.
    func heartbeat() {
        now = clock()
        guard running != nil else { return }
        if now.timeIntervalSince(lastHeartbeat) >= Self.heartbeatInterval {
            lastHeartbeat = now
            _ = try? db.run("UPDATE time_entries SET timer_alive_at = ? WHERE timer_started_at IS NOT NULL",
                        [.double(now.timeIntervalSince1970)])
        }
        noteScheduledStop()
        if pendingInterruption?.reason == .scheduled { presentInterruptionIfBack() }
    }

    /// The most recent daily time at or before `date`, if that option is on.
    func latestScheduledStop(atOrBefore date: Date) -> Date? {
        let settings = autoStopSettings
        guard settings.atTimeEnabled,
              var cutoff = calendar.date(bySettingHour: settings.atMinuteOfDay / 60, minute: settings.atMinuteOfDay % 60,
                                         second: 0, of: date) else { return nil }
        if cutoff > date, let previous = calendar.date(byAdding: .day, value: -1, to: cutoff) { cutoff = previous }
        return cutoff
    }

    /// What to do with the time since an interruption. For anything but idle time, the
    /// time removed runs up to now (the click), not to when the window opened.
    /// Returns false if the timer was stopped or restarted in the meantime.
    @discardableResult
    func resolveInterruption(_ event: IdleEvent, _ choice: InterruptionChoice) -> Bool {
        let end = event.reason == .idle ? event.idleEnd : max(clock(), event.idleEnd)
        let span = IdleEvent(entryId: event.entryId, idleStart: event.idleStart, idleEnd: end, reason: event.reason)
        var applied = true
        switch choice {
        case .keep: break
        case .remove: applied = removeIdleTime(span, stop: false)
        case .stop: applied = removeIdleTime(span, stop: true)
        }
        if interruptionPrompt == event {
            interruptionPrompt = nil
            pendingInterruption = nil
            lastHandledScheduledStop = latestScheduledStop(atOrBefore: clock())
        }
        return applied
    }

    /// Records an interruption of the running timer, keeping the earliest one when
    /// several happen while you're away (e.g. the screen locks, then the Mac sleeps).
    private func noteInterruption(_ reason: InterruptionReason, at date: Date) {
        guard interruptionPrompt == nil, let running, let start = running.timerStartedAt else { return }
        let since = max(date, start)
        if let pending = pendingInterruption, pending.entryId == running.id, pending.since <= since { return }
        pendingInterruption = PendingInterruption(entryId: running.id, reason: reason, since: since)
    }

    /// Once you're back (awake, unlocked, launched), opens the window for the pending
    /// interruption. Short ones (a quick lock, a relaunch) and ones whose timer has since
    /// stopped or changed are dropped without asking.
    private func presentInterruptionIfBack() {
        guard interruptionPrompt == nil, !isScreenLocked, let pending = pendingInterruption else { return }
        let now = clock()
        guard let running, running.id == pending.entryId, let start = running.timerStartedAt, start <= pending.since,
              pending.reason == .scheduled || now.timeIntervalSince(pending.since) >= Self.minimumInterruption else {
            pendingInterruption = nil
            return
        }
        let event = IdleEvent(entryId: pending.entryId, idleStart: pending.since, idleEnd: max(now, pending.since),
                              reason: pending.reason)
        interruptionPrompt = event
        onInterruptionPrompt?(event)
    }

    private func noteScheduledStop() {
        guard let start = running?.timerStartedAt, let cutoff = latestScheduledStop(atOrBefore: clock()), start < cutoff,
              lastHandledScheduledStop.map({ $0 < cutoff }) ?? true else { return }
        noteInterruption(.scheduled, at: cutoff)
    }

    /// With "ask when Cosecha quits" on, a timer still running at launch with no quit on
    /// record means the app died (crash, force quit, power loss): ask from its last heartbeat.
    /// A fresh heartbeat (quick relaunch) or a timer from before heartbeats existed is left alone.
    private func noteUnexpectedQuit() {
        guard let running, let start = running.timerStartedAt,
              let alive = try? db.query("SELECT timer_alive_at FROM time_entries WHERE id = ?", [.int(running.id)], {
                  $0.optionalDouble(0)
              }).first.flatMap({ $0 }) else { return }
        let aliveAt = max(Date(timeIntervalSince1970: alive), start)
        guard clock().timeIntervalSince(aliveAt) > Self.staleHeartbeat else { return }
        noteInterruption(.unexpectedQuit, at: aliveAt)
    }

    private func saveInterruptionState() {
        guard let defaults else { return }
        if let pendingInterruption, let data = try? JSONEncoder().encode(pendingInterruption) {
            defaults.set(data, forKey: Self.pendingKey)
        } else {
            defaults.removeObject(forKey: Self.pendingKey)
        }
        defaults.set(lastHandledScheduledStop, forKey: Self.scheduledHandledKey)
    }

    private static let pendingKey = "interruption.pending"
    private static let scheduledHandledKey = "interruption.lastScheduledHandled"
    /// Away for less than this (a quick lock, a relaunch) isn't worth asking about.
    static let minimumInterruption: TimeInterval = 60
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
                "UPDATE projects SET client_id = ?, name = ?, color = ?, archived = ?, billable = ?, hourly_rate = ? WHERE id = ?",
                [.optional(project.clientId), .text(name), .text(project.colorHex), .int(project.archived ? 1 : 0),
                 .int(project.billable ? 1 : 0), .optional(project.hourlyRate), .int(project.id)]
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
            try db.run("UPDATE tasks SET name = ?, archived = ?, billable = ?, hourly_rate = ? WHERE id = ?",
                       [.text(name), .int(task.archived ? 1 : 0), .int(task.billable ? 1 : 0), .optional(task.hourlyRate), .int(task.id)])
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

    // MARK: - Favorites

    func addFavorite(projectId: Int64, taskId: Int64?) {
        guard !isFavorite(projectId: projectId, taskId: taskId) else { return }
        perform {
            try db.run("INSERT INTO favorites (project_id, task_id, sort_order) VALUES (?, ?, (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM favorites))",
                       [.int(projectId), .optional(taskId)])
        }
    }

    func removeFavorite(projectId: Int64, taskId: Int64?) {
        perform { try db.run("DELETE FROM favorites WHERE project_id = ? AND task_id IS ?", [.int(projectId), .optional(taskId)]) }
    }

    func toggleFavorite(projectId: Int64, taskId: Int64?) {
        if isFavorite(projectId: projectId, taskId: taskId) {
            removeFavorite(projectId: projectId, taskId: taskId)
        } else {
            addFavorite(projectId: projectId, taskId: taskId)
        }
    }

    func moveFavorites(from source: IndexSet, to destination: Int) {
        var ordered = favorites
        ordered.move(fromOffsets: source, toOffset: destination)
        perform {
            try db.transaction {
                for (index, favorite) in ordered.enumerated() {
                    try db.run("UPDATE favorites SET sort_order = ? WHERE id = ?", [.int(Int64(index)), .int(favorite.id)])
                }
            }
        }
    }

    func start(_ favorite: Favorite) {
        startTimer(projectId: favorite.projectId, taskId: favorite.taskId, notes: "")
    }

    // MARK: - Reports and backups

    /// Entries whose day is between `start` and `end` (inclusive), oldest first.
    func entries(from start: Date, to end: Date) -> [TimeEntry] {
        do {
            return try db.query(Self.entrySelect + " WHERE spent_date BETWEEN ? AND ? ORDER BY spent_date, COALESCE(started_at, created_at), id",
                                [.text(DayKey.string(start, calendar: calendar)), .text(DayKey.string(end, calendar: calendar))], Self.entry)
        } catch {
            lastError = error.localizedDescription
            return []
        }
    }

    /// The first day with any tracked time, for "All time" reports.
    var firstTrackedDay: Date? {
        guard let key = try? db.query("SELECT MIN(spent_date) FROM time_entries") { $0.optionalString(0) }.first ?? nil else { return nil }
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Writes a consistent copy of the database (safe while Cosecha is using it).
    func backup(to url: URL) throws {
        try db.run("VACUUM INTO ?", [.text(url.path)])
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
            projects = try db.query("SELECT id, client_id, name, color, archived, billable, hourly_rate FROM projects ORDER BY name COLLATE NOCASE") {
                Project(id: $0.int(0), clientId: $0.optionalInt(1), name: $0.string(2), colorHex: $0.string(3), archived: $0.bool(4),
                        billable: $0.bool(5), hourlyRate: $0.optionalDouble(6))
            }
            tasks = try db.query("SELECT id, name, archived, billable, hourly_rate FROM tasks ORDER BY name COLLATE NOCASE") {
                TaskItem(id: $0.int(0), name: $0.string(1), archived: $0.bool(2), billable: $0.bool(3), hourlyRate: $0.optionalDouble(4))
            }
            clientsById = Dictionary(uniqueKeysWithValues: clients.map { ($0.id, $0) })
            projectsById = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
            tasksById = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
            running = try db.query(Self.entrySelect + " WHERE timer_started_at IS NOT NULL ORDER BY timer_started_at DESC LIMIT 1", [], Self.entry).first
            lastUsedProjectId = try db.query("SELECT project_id FROM time_entries ORDER BY updated_at DESC LIMIT 1") { $0.int(0) }.first
            favorites = try db.query("SELECT id, project_id, task_id FROM favorites ORDER BY sort_order, id") {
                Favorite(id: $0.int(0), projectId: $0.int(1), taskId: $0.optionalInt(2))
            }
            let usageSince = calendar.date(byAdding: .day, value: -90, to: today) ?? today
            projectUsage = Dictionary(uniqueKeysWithValues: try db.query(
                "SELECT project_id, COUNT(*) FROM time_entries WHERE spent_date >= ? GROUP BY project_id",
                [.text(DayKey.string(usageSince, calendar: calendar))]
            ) { ($0.int(0), Int($0.int(1))) })
            let ranges = summaryRanges
            let sums = try ranges.map { range in
                try db.query("SELECT COALESCE(SUM(seconds), 0) FROM time_entries WHERE spent_date BETWEEN ? AND ?",
                             [.text(range.0), .text(range.1)]) { $0.double(0) }.first ?? 0
            }
            summaryStored = TimeSummary(today: sums[0], yesterday: sums[1], week: sums[2], month: sums[3])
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
            let keys = weekDates.map { DayKey.string($0, calendar: calendar) }
            weekStoredByDay = Dictionary(uniqueKeysWithValues: try db.query(
                "SELECT spent_date, SUM(seconds) FROM time_entries WHERE spent_date BETWEEN ? AND ? GROUP BY spent_date",
                [.text(keys.first ?? ""), .text(keys.last ?? "")]
            ) { ($0.string(0), $0.double(1)) })
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// First and last day of the selected day's week.
    var selectedWeek: (start: Date, end: Date) {
        let dates = weekDates
        return (dates.first ?? selectedDay, dates.last ?? selectedDay)
    }

    private var weekDates: [Date] {
        guard let start = calendar.dateInterval(of: .weekOfYear, for: selectedDay)?.start else { return [selectedDay] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }

    /// Day-key ranges for today, yesterday, this week and this month.
    private var summaryRanges: [(String, String)] {
        let today = self.today
        func key(_ date: Date?) -> String { DayKey.string(date ?? today, calendar: calendar) }
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        let week = calendar.dateInterval(of: .weekOfYear, for: today)
        let month = calendar.dateInterval(of: .month, for: today)
        func last(_ interval: DateInterval?) -> Date? { interval.map { $0.end.addingTimeInterval(-1) } }
        return [
            (key(today), key(today)),
            (key(yesterday), key(yesterday)),
            (key(week?.start), key(last(week))),
            (key(month?.start), key(last(month))),
        ]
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
        "SELECT id, project_id, task_id, notes, spent_date, seconds, timer_started_at, started_at, ended_at FROM time_entries"

    private static func entry(_ row: Row) -> TimeEntry {
        TimeEntry(
            id: row.int(0),
            projectId: row.int(1),
            taskId: row.optionalInt(2),
            notes: row.string(3),
            spentDate: row.string(4),
            seconds: row.double(5),
            timerStartedAt: row.optionalDouble(6).map { Date(timeIntervalSince1970: $0) },
            startedAt: row.optionalDouble(7).map { Date(timeIntervalSince1970: $0) },
            endedAt: row.optionalDouble(8).map { Date(timeIntervalSince1970: $0) }
        )
    }
}

import AppKit
import Foundation
import Testing
@testable import Cosecha

@Suite struct IdleTrackerTests {
    let start = Date(timeIntervalSince1970: 1_000_000)

    func running(id: Int64 = 1, startedAt: Date) -> TimeEntry {
        TimeEntry(id: id, projectId: 1, taskId: nil, notes: "", spentDate: "2026-12-03", seconds: 0, timerStartedAt: startedAt)
    }

    @Test func reportsIdleStretchWhenUserReturns() throws {
        var tracker = IdleTracker(threshold: 600)
        let entry = running(startedAt: start)
        // 20 minutes in, the user has been idle for 12 minutes.
        #expect(tracker.update(idleSeconds: 720, now: start + 1200, running: entry) == nil)
        // Back at 25 minutes: last input 2 seconds ago.
        let result = tracker.update(idleSeconds: 2, now: start + 1500, running: entry)
        let event = try #require(result)
        #expect(event.idleStart == start + 480)
        #expect(event.idleEnd == start + 1498)
        #expect(tracker.idleSince == nil)
    }

    @Test func ignoresShortIdleAndStoppedTimers() {
        var tracker = IdleTracker(threshold: 600)
        let entry = running(startedAt: start)
        #expect(tracker.update(idleSeconds: 300, now: start + 400, running: entry) == nil)
        #expect(tracker.update(idleSeconds: 1, now: start + 401, running: entry) == nil)

        #expect(tracker.update(idleSeconds: 700, now: start + 1200, running: entry) == nil)
        #expect(tracker.update(idleSeconds: 1, now: start + 1300, running: nil) == nil)
        #expect(tracker.idleSince == nil)
    }

    @Test func dropsIdleWhenAnotherTimerStarted() {
        var tracker = IdleTracker(threshold: 600)
        #expect(tracker.update(idleSeconds: 700, now: start + 1200, running: running(id: 1, startedAt: start)) == nil)
        #expect(tracker.update(idleSeconds: 1, now: start + 1300, running: running(id: 2, startedAt: start + 1250)) == nil)
    }

    @Test func sleepCountsFromTheMomentItStarts() throws {
        var tracker = IdleTracker(threshold: 600)
        let entry = running(startedAt: start)
        tracker.noteSleep(at: start + 100, running: entry)
        let result = tracker.update(idleSeconds: 1, now: start + 3700, running: entry)
        let event = try #require(result)
        #expect(event.idleStart == start + 100)
        #expect(event.duration == 3599)
    }

    @Test func idleNeverStartsBeforeTheTimer() throws {
        var tracker = IdleTracker(threshold: 600)
        let entry = running(startedAt: start)
        #expect(tracker.update(idleSeconds: 5000, now: start + 1000, running: entry) == nil)
        let result = tracker.update(idleSeconds: 0, now: start + 1000, running: entry)
        let event = try #require(result)
        #expect(event.idleStart == start)
    }
}

@MainActor
@Suite struct IdleStoreTests {
    let clock: TestClock
    let store: Store
    let projectA: Int64
    let projectB: Int64

    init() throws {
        clock = TestClock(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 9))!)
        let clock = self.clock
        store = try Store(databasePath: ":memory:", clock: { clock.now })
        projectA = try #require(store.addProject(name: "Alpha", clientId: nil))
        projectB = try #require(store.addProject(name: "Beta", clientId: nil))
    }

    /// Timer runs 60 min, of which minutes 20–50 were idle.
    func idleScenario() throws -> IdleEvent {
        let start = clock.now
        store.startTimer(projectId: projectA, taskId: nil, notes: "")
        clock.advance(minutes: 60)
        let entry = try #require(store.running)
        return IdleEvent(entryId: entry.id, idleStart: start + 20 * 60, idleEnd: start + 50 * 60)
    }

    @Test func continueAndRemoveIdleKeepsTimerRunning() throws {
        let event = try idleScenario()
        #expect(store.removeIdleTime(event, stop: false))
        let running = try #require(store.running)
        #expect(running.total(at: clock.now) == 1800.0)
    }

    @Test func stopAndRemoveIdleStopsWhenIdleBegan() throws {
        let event = try idleScenario()
        #expect(store.removeIdleTime(event, stop: true))
        #expect(store.running == nil)
        #expect(store.entries.first?.seconds == 1200.0)
    }

    @Test func moveIdleToNewEntry() throws {
        let event = try idleScenario()
        store.moveIdleTimeToNewEntry(event, projectId: projectB, taskId: nil, notes: "lunch call")
        #expect(store.running?.total(at: clock.now) == 1800.0)
        let moved = try #require(store.entries.first { $0.projectId == projectB })
        #expect(moved.seconds == 30 * 60)
        #expect(moved.notes == "lunch call")
        #expect(!moved.isRunning)
    }

    @Test func idleChoiceIsIgnoredIfTimerChangedMeanwhile() throws {
        let event = try idleScenario()
        store.stopRunning()
        #expect(!store.removeIdleTime(event, stop: false))
        #expect(store.entries.first?.seconds == 3600.0)
    }

    @Test func shortcutTogglesLastTimer() throws {
        store.startTimer(projectId: projectA, taskId: nil, notes: "a")
        clock.advance(minutes: 10)
        store.toggleLastTimer()
        #expect(store.running == nil)
        clock.advance(minutes: 5)
        store.toggleLastTimer()
        #expect(store.running?.notes == "a")
        #expect(store.entries.count == 1)
    }
}

@MainActor
@Suite struct SettingsTests {
    @Test func shortcutsPersistAndCanBeCleared() throws {
        let suite = "cosecha-tests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.shortcut(for: .togglePopover) == ShortcutAction.togglePopover.defaultShortcut)
        let custom = Shortcut(keyCode: 49, modifiers: NSEvent.ModifierFlags([.option]).rawValue, key: "Space")
        settings.setShortcut(custom, for: .togglePopover)
        settings.setShortcut(nil, for: .newEntry)
        settings.idleThresholdMinutes = 15

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.shortcut(for: .togglePopover) == custom)
        #expect(reloaded.shortcut(for: .newEntry) == nil)
        #expect(reloaded.idleThresholdMinutes == 15)
        #expect(custom.displayString == "⌥Space")

        reloaded.restoreDefaultShortcuts()
        #expect(AppSettings(defaults: defaults).shortcut(for: .newEntry) == ShortcutAction.newEntry.defaultShortcut)
    }
}

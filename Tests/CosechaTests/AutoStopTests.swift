import Foundation
import Testing
@testable import Cosecha

@MainActor
@Suite struct AutoStopTests {
    let clock: TestClock
    let store: Store
    let project: Int64
    let calendar = Calendar.current

    init() throws {
        let start = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 10))!
        clock = TestClock(start)
        let clock = self.clock
        store = try Store(databasePath: ":memory:", clock: { clock.now })
        project = try #require(store.addProject(name: "Alpha", clientId: nil))
    }

    private func at(hour: Int, minute: Int = 0, dayOffset: Int = 0) -> Date {
        let base = calendar.date(from: DateComponents(year: 2026, month: 11, day: 6 + dayOffset))!
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: base)!
    }

    @Test func dayChangeClearsYesterdaysHoursWithoutOpeningThePopover() {
        store.addEntry(projectId: project, taskId: nil, notes: "", seconds: 3600, on: at(hour: 0))
        #expect(store.summary.today == 3600)

        clock.advance(minutes: 15 * 60)  // 01:00 the next day
        store.handle(.dayChanged)

        #expect(store.selectedDay == at(hour: 0, dayOffset: 1))
        #expect(store.summary.today == 0)
        #expect(store.summary.yesterday == 3600)
        #expect(store.entries.isEmpty)
    }

    @Test func wakingOnANewDayClearsYesterdaysHours() {
        store.addEntry(projectId: project, taskId: nil, notes: "", seconds: 3600, on: at(hour: 0))
        clock.advance(minutes: 22 * 60)
        store.handle(.didWake)

        #expect(store.summary.today == 0)
        #expect(store.selectedDay == at(hour: 0, dayOffset: 1))
    }

    private var seconds: Double { store.entries.first?.total(at: clock.now) ?? 0 }

    @Test func sleepKeepsTheTimerRunningAndAsksOnWake() throws {
        var shown: [IdleEvent] = []
        store.onInterruptionPrompt = { shown.append($0) }
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 25)
        store.handle(.willSleep)
        clock.advance(minutes: 90)  // asleep
        store.handle(.didWake)

        #expect(store.running != nil)
        let event = try #require(store.interruptionPrompt)
        #expect(shown == [event])
        #expect(event.reason == .sleep)
        #expect(event.duration == 90 * 60)
    }

    @Test func keepingTheTimeLeavesTheTimerAlone() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 25)
        store.handle(.willSleep)
        clock.advance(minutes: 90)
        store.handle(.didWake)
        store.resolveInterruption(try #require(store.interruptionPrompt), .keep)

        #expect(store.running != nil)
        #expect(seconds == 115 * 60)
        #expect(store.interruptionPrompt == nil)
        #expect(store.pendingInterruption == nil)
    }

    @Test func removingTheTimeCutsUpToTheClickAndKeepsTiming() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 25)
        store.handle(.willSleep)
        clock.advance(minutes: 90)
        store.handle(.didWake)
        let event = try #require(store.interruptionPrompt)
        clock.advance(minutes: 2)  // reading the window
        #expect(store.resolveInterruption(event, .remove))

        #expect(store.running != nil)
        #expect(seconds == 25 * 60)
        clock.advance(minutes: 10)
        #expect(seconds == 35 * 60)
    }

    @Test func stoppingCutsAtTheMomentOfTheEvent() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 25)
        store.handle(.willSleep)
        clock.advance(minutes: 90)
        store.handle(.didWake)
        clock.advance(minutes: 2)
        store.resolveInterruption(try #require(store.interruptionPrompt), .stop)

        #expect(store.running == nil)
        // Seconds go through SQLite as doubles, so allow for rounding.
        #expect(abs((store.entries.first?.seconds ?? 0) - 25 * 60) < 0.001)
    }

    @Test func sleepAfterIdleTimeCountsFromTheLastInput() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 30)
        let lastInput = clock.now
        clock.advance(minutes: 15)
        store.idleSince = { lastInput }
        store.handle(.willSleep)
        clock.advance(minutes: 60)
        store.handle(.didWake)

        #expect(store.interruptionPrompt?.idleStart == lastInput)
    }

    @Test func lockedScreenWaitsForUnlockAndKeepsTheEarliestEvent() throws {
        store.autoStopSettings.onScreenLock = true
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 10)
        let lockedAt = clock.now
        store.handle(.screenLocked)
        clock.advance(minutes: 5)
        store.handle(.willSleep)
        clock.advance(minutes: 60)
        store.handle(.didWake)
        #expect(store.interruptionPrompt == nil)  // still at the lock screen

        store.handle(.screenUnlocked)
        let event = try #require(store.interruptionPrompt)
        #expect(event.reason == .screenLock)
        #expect(event.idleStart == lockedAt)
    }

    @Test func shortInterruptionsAreNotWorthAsking() throws {
        store.autoStopSettings.onScreenLock = true
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 10)
        store.handle(.screenLocked)
        clock.now = clock.now.addingTimeInterval(20)
        store.handle(.screenUnlocked)

        #expect(store.interruptionPrompt == nil)
        #expect(store.pendingInterruption == nil)
    }

    @Test func eventsRespectTheirToggles() throws {
        store.autoStopSettings.onSleep = false
        store.autoStopSettings.onQuit = false
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 5)
        store.handle(.willSleep)
        store.handle(.screenLocked)  // off by default
        store.handle(.willPowerOff)
        store.handle(.willQuit)
        #expect(store.pendingInterruption == nil)

        store.autoStopSettings.onScreenLock = true
        store.handle(.screenLocked)
        #expect(store.pendingInterruption?.reason == .screenLock)
    }

    @Test func aTimerStoppedWhileAwayIsNotAskedAbout() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 10)
        store.handle(.willSleep)
        store.stopRunning()
        clock.advance(minutes: 60)
        store.handle(.didWake)

        #expect(store.interruptionPrompt == nil)
        #expect(store.pendingInterruption == nil)
    }

    @Test func quitAsksOnTheNextLaunch() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 10)
        let quitAt = clock.now
        store.handle(.willQuit)
        #expect(store.running != nil)
        clock.advance(minutes: 45)
        store.handle(.launched)

        let event = try #require(store.interruptionPrompt)
        #expect(event.reason == .quit)
        #expect(event.idleStart == quitAt)
    }

    @Test func pendingInterruptionSurvivesARelaunch() throws {
        let suite = "cosecha.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let clock = self.clock
        let first = try Store(databasePath: path, clock: { clock.now }, defaults: defaults)
        let alpha = try #require(first.addProject(name: "Alpha", clientId: nil))
        first.startTimer(projectId: alpha, taskId: nil, notes: "")
        clock.advance(minutes: 10)
        first.handle(.willPowerOff)
        first.handle(.willQuit)

        clock.advance(minutes: 600)
        let second = try Store(databasePath: path, clock: { clock.now }, defaults: defaults)
        second.handle(.launched)
        #expect(second.interruptionPrompt?.reason == .shutdown)
    }

    @Test func timerLeftByACrashAsksFromLastHeartbeat() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 40)
        store.heartbeat()            // last sign of life
        let alive = clock.now
        clock.advance(minutes: 180)  // app was dead
        store.handle(.launched)

        #expect(store.running != nil)
        let event = try #require(store.interruptionPrompt)
        #expect(event.reason == .unexpectedQuit)
        #expect(event.idleStart == alive)
        store.resolveInterruption(event, .stop)
        #expect(store.entries.first?.seconds == 2400)
    }

    @Test func quickRelaunchDoesNotAsk() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 40)
        store.heartbeat()
        clock.advance(minutes: 1)
        store.handle(.launched)
        #expect(store.running != nil)
        #expect(store.interruptionPrompt == nil)
    }

    @Test func crashRecoveryIsOffWhenQuittingIsNotAskedAbout() throws {
        store.autoStopSettings.onQuit = false
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 300)
        store.handle(.launched)
        #expect(store.interruptionPrompt == nil)
    }

    @Test func dailyTimeAsksRightAwayAndOnlyOnce() throws {
        store.autoStopSettings.atMinuteOfDay = 18 * 60
        store.autoStopSettings.atTimeEnabled = true
        clock.now = at(hour: 17)
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.now = at(hour: 17, minute: 59)
        store.heartbeat()
        #expect(store.interruptionPrompt == nil)

        clock.now = at(hour: 18, minute: 0)
        store.heartbeat()
        let event = try #require(store.interruptionPrompt)
        #expect(event.reason == .scheduled)
        #expect(store.running != nil)

        clock.now = at(hour: 18, minute: 3)
        store.resolveInterruption(event, .keep)
        clock.now = at(hour: 19)
        store.heartbeat()
        #expect(store.interruptionPrompt == nil)
        #expect(seconds == 2 * 3600)
    }

    @Test func dailyTimeMissedWhileAsleepAsksOnWake() throws {
        store.autoStopSettings.onSleep = false
        store.autoStopSettings.atMinuteOfDay = 18 * 60
        store.autoStopSettings.atTimeEnabled = true
        clock.now = at(hour: 17, minute: 30)
        store.startTimer(projectId: project, taskId: nil, notes: "")
        store.handle(.willSleep)
        clock.now = at(hour: 9, dayOffset: 1)
        store.handle(.didWake)

        let event = try #require(store.interruptionPrompt)
        #expect(event.reason == .scheduled)
        #expect(event.idleStart == at(hour: 18))
        store.resolveInterruption(event, .stop)
        store.goToToday()
        store.shiftDay(by: -1)
        #expect(store.entries.first?.seconds == 1800)
    }

    @Test func timerStartedAfterTheDailyTimeIsAskedTheNextDay() throws {
        store.autoStopSettings.atMinuteOfDay = 18 * 60
        store.autoStopSettings.atTimeEnabled = true
        clock.now = at(hour: 19)
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.now = at(hour: 23, minute: 30)
        store.heartbeat()
        #expect(store.interruptionPrompt == nil)

        clock.now = at(hour: 18, dayOffset: 1)
        store.heartbeat()
        #expect(store.interruptionPrompt?.reason == .scheduled)
    }

    @Test func turningOnTheDailyTimeLaterDoesNotAskAboutTodaysPastTime() throws {
        clock.now = at(hour: 9)
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.now = at(hour: 19)
        store.autoStopSettings.atMinuteOfDay = 18 * 60
        store.autoStopSettings.atTimeEnabled = true
        store.heartbeat()
        #expect(store.interruptionPrompt == nil)
    }

    @Test func settingsRoundTripThroughUserDefaults() throws {
        let suite = "cosecha.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(AutoStopSettings(defaults: defaults) == AutoStopSettings())
        var settings = AutoStopSettings()
        settings.onSleep = false
        settings.onScreenLock = true
        settings.atTimeEnabled = true
        settings.atMinuteOfDay = 17 * 60 + 45
        settings.save(to: defaults)
        #expect(AutoStopSettings(defaults: defaults) == settings)
    }
}

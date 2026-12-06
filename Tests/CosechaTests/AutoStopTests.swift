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

    @Test func sleepStopsTimerAtTheMomentOfSleep() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 25)
        store.handle(.willSleep)
        clock.advance(minutes: 90)  // asleep
        store.handle(.didWake)

        #expect(store.running == nil)
        #expect(store.entries.first?.seconds == 1500)
        #expect(store.autoStopNotice?.reason == .sleep)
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
        #expect(store.running != nil)
        #expect(store.autoStopNotice == nil)

        store.autoStopSettings.onScreenLock = true
        store.handle(.screenLocked)
        #expect(store.running == nil)
        #expect(store.autoStopNotice?.reason == .screenLock)
    }

    @Test func quitAndShutdownStopTheTimer() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 10)
        store.handle(.willPowerOff)
        #expect(store.running == nil)
        #expect(store.autoStopNotice?.reason == .shutdown)

        store.resume(try #require(store.entries.first))
        #expect(store.autoStopNotice == nil)  // starting a timer clears the notice
        clock.advance(minutes: 5)
        store.handle(.willQuit)
        #expect(store.entries.first?.seconds == 900)
        #expect(store.autoStopNotice?.reason == .quit)
    }

    @Test func timerLeftByACrashStopsAtLastHeartbeat() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 40)
        store.heartbeat()            // last sign of life
        clock.advance(minutes: 180)  // app was dead
        store.handle(.launched)

        #expect(store.running == nil)
        #expect(store.entries.first?.seconds == 2400)
        #expect(store.autoStopNotice?.reason == .unexpectedQuit)
    }

    @Test func quickRelaunchKeepsTheTimerRunning() throws {
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 40)
        store.heartbeat()
        clock.advance(minutes: 1)
        store.handle(.launched)
        #expect(store.running != nil)
    }

    @Test func crashRecoveryIsOffWhenTimersShouldSurviveQuitting() throws {
        store.autoStopSettings.onQuit = false
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.advance(minutes: 300)
        store.handle(.launched)
        #expect(store.running != nil)
    }

    @Test func dailyStopTimeCutsTheTimerAtThatTime() throws {
        store.autoStopSettings.atMinuteOfDay = 18 * 60
        store.autoStopSettings.atTimeEnabled = true
        clock.now = at(hour: 17)
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.now = at(hour: 17, minute: 59)
        store.heartbeat()
        #expect(store.running != nil)

        clock.now = at(hour: 18, minute: 0)
        store.heartbeat()
        #expect(store.running == nil)
        #expect(store.entries.first?.seconds == 3600)
        #expect(store.autoStopNotice?.reason == .scheduled)
    }

    @Test func dailyStopAppliesToTimeMissedWhileAsleep() throws {
        store.autoStopSettings.onSleep = false
        store.autoStopSettings.atMinuteOfDay = 18 * 60
        store.autoStopSettings.atTimeEnabled = true
        clock.now = at(hour: 17, minute: 30)
        store.startTimer(projectId: project, taskId: nil, notes: "")
        store.handle(.willSleep)
        clock.now = at(hour: 9, dayOffset: 1)
        store.handle(.didWake)

        #expect(store.running == nil)
        store.goToToday()
        store.shiftDay(by: -1)
        #expect(store.entries.first?.seconds == 1800)
    }

    @Test func timerStartedAfterTheDailyStopKeepsRunning() throws {
        store.autoStopSettings.atMinuteOfDay = 18 * 60
        store.autoStopSettings.atTimeEnabled = true
        clock.now = at(hour: 19)
        store.startTimer(projectId: project, taskId: nil, notes: "")
        clock.now = at(hour: 23, minute: 30)
        store.heartbeat()
        #expect(store.running != nil)

        clock.now = at(hour: 18, dayOffset: 1)
        store.heartbeat()
        #expect(store.running == nil)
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

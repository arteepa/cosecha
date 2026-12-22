import Foundation
import Testing
@testable import Cosecha

final class TestClock {
    var now: Date
    init(_ now: Date) { self.now = now }
    func advance(minutes: Double) { now = now.addingTimeInterval(minutes * 60) }
}

@Suite struct DurationTextTests {
    @Test func parsesTypedInput() {
        #expect(DurationText.parse("1:30") == 5400)
        #expect(DurationText.parse(":45") == 2700)
        #expect(DurationText.parse("2:") == 7200)
        #expect(DurationText.parse("33") == 1980)
        #expect(DurationText.parse("90") == 5400)
        #expect(DurationText.parse("1.5") == 90)
        #expect(DurationText.parse("1.5h") == 5400)
        #expect(DurationText.parse("1,25h") == 4500)
        #expect(DurationText.parse("90m") == 5400)
        #expect(DurationText.parse("2h") == 7200)
        #expect(DurationText.parse("") == nil)
        #expect(DurationText.parse("1:75") == nil)
        #expect(DurationText.parse("abc") == nil)
        #expect(DurationText.parse("-1") == nil)
    }

    @Test func formatsWithSeconds() {
        #expect(DurationText.format(0) == "0:00:00")
        #expect(DurationText.format(59) == "0:00:59")
        #expect(DurationText.format(309.9) == "0:05:09")
        #expect(DurationText.format(5400) == "1:30:00")
        #expect(DurationText.format(36000 + 61) == "10:01:01")
        #expect(DurationText.format(-5) == "0:00:00")
    }

    @Test func parsesSecondsAndRoundTripsFormat() {
        #expect(DurationText.parse("1:30:15") == 5415)
        #expect(DurationText.parse("0:00:59") == 59)
        #expect(DurationText.parse("1:30:60") == nil)
        #expect(DurationText.parse("1:2:3:4") == nil)
        for seconds in [0.0, 59, 5415, 36061] {
            #expect(DurationText.parse(DurationText.format(seconds)) == seconds)
        }
    }
}

@MainActor
@Suite struct StoreTests {
    let clock: TestClock
    let store: Store
    let projectA: Int64
    let projectB: Int64

    init() throws {
        let start = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 6, hour: 10))!
        clock = TestClock(start)
        let clock = self.clock
        store = try Store(databasePath: ":memory:", clock: { clock.now })
        projectA = try #require(store.addProject(name: "Alpha", clientId: nil))
        projectB = try #require(store.addProject(name: "Beta", clientId: nil))
    }

    @Test func timerAccumulatesAcrossStartStop() throws {
        store.startTimer(projectId: projectA, taskId: nil, notes: "  write spec ")
        clock.advance(minutes: 30)
        let entry = try #require(store.running)
        #expect(entry.notes == "write spec")
        store.stop(entry)
        #expect(store.running == nil)
        #expect(store.entries.first?.seconds == 1800)

        clock.advance(minutes: 60)
        store.resume(try #require(store.entries.first))
        clock.advance(minutes: 15)
        store.stopRunning()
        #expect(store.entries.count == 1)
        #expect(store.entries.first?.seconds == 2700)
    }

    @Test func startingAnotherTimerStopsTheRunningOne() throws {
        store.startTimer(projectId: projectA, taskId: nil, notes: "")
        clock.advance(minutes: 20)
        store.startTimer(projectId: projectB, taskId: nil, notes: "")
        clock.advance(minutes: 10)

        #expect(store.entries.count == 2)
        let alpha = try #require(store.entries.first { $0.projectId == projectA })
        #expect(!alpha.isRunning)
        #expect(alpha.seconds == 1200)
        #expect(store.running?.projectId == projectB)
        #expect(store.dayTotal == 1200)  // `now` refreshes on reload or tick
        store.stopRunning()
        #expect(store.dayTotal == 1800)
    }

    @Test func openingThePopoverGoesBackToToday() throws {
        store.shiftDay(by: -3)
        #expect(!store.isSelectedDayToday)

        store.popoverOpened()

        #expect(store.isSelectedDayToday)
    }

    @Test func resumingAPastEntryStartsANewOneToday() throws {
        store.shiftDay(by: -1)
        store.addEntry(projectId: projectA, taskId: nil, notes: "yesterday", seconds: 3600, on: store.selectedDay)
        let old = try #require(store.entries.first)

        store.resume(old)

        #expect(store.isSelectedDayToday)
        let running = try #require(store.running)
        #expect(running.id != old.id)
        #expect(running.notes == "yesterday")
        #expect(running.seconds == 0)
    }

    @Test func editingTimeOnRunningEntryKeepsItRunning() throws {
        store.startTimer(projectId: projectA, taskId: nil, notes: "")
        clock.advance(minutes: 5)
        let entry = try #require(store.running)
        store.update(entry, projectId: projectB, taskId: nil, notes: "fixed", seconds: 3600)
        clock.advance(minutes: 10)
        store.stopRunning()

        let updated = try #require(store.entries.first)
        #expect(updated.projectId == projectB)
        #expect(updated.notes == "fixed")
        #expect(updated.seconds == 3600 + 600)
    }

    @Test func taskIsOptionalAndWeekTotalIncludesOtherDays() throws {
        store.addTask(name: "Design")
        let task = try #require(store.tasks.first)
        store.addEntry(projectId: projectA, taskId: task.id, notes: "", seconds: 1800, on: store.selectedDay)
        store.addEntry(projectId: projectB, taskId: nil, notes: "", seconds: 900, on: store.selectedDay)
        #expect(store.entries.map(\.taskId) == [task.id, nil])
        #expect(store.weekTotal >= 2700)
    }
}

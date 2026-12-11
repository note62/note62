import Foundation
import TasksKit
import Testing

@testable import SharedUI

/// The scenarios of phase 3 for notifications (docs/15, docs/07): when a reminder fires, and what the buttons do to
/// the plan that follows. Each test goes through the whole chain: file, index, planner, notification center.
private let prague = TimeZone(identifier: "Europe/Prague")!
private let newYork = TimeZone(identifier: "America/New_York")!

private func at(_ text: String, in zone: TimeZone = prague) -> Date {
    let parts = text.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(
        from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]))!
}

@MainActor
private func respond(
    _ harness: Harness, _ action: TaskReminderAction, text: String, path: String = "A.md"
) async throws -> TaskNotificationResponse {
    let notes = try #require(await harness.session.index?.notes())
    let tasks = try await harness.session.index?.tasks(inNote: try #require(notes.first { $0.path == path }).id) ?? []
    let task = try #require(tasks.first { $0.task.text == text })
    return TaskNotificationResponse(
        kind: .action(action), vaultID: harness.session.vault.id, taskID: task.id, notePath: path, line: task.line,
        source: task.task.source)
}

@MainActor
private func press(_ harness: Harness, _ action: TaskReminderAction, text: String) async throws {
    let reply = try await respond(harness, action, text: text)
    await harness.service.perform(reply, in: harness.session)
    // The index follows the written file a moment later: plan when it knows what the file says.
    let expected = Set(TaskItem.parseAll(in: try harness.read("A.md")).map(\.source))
    let notes = try #require(await harness.session.index?.notes())
    let note = try #require(notes.first { $0.path == "A.md" })
    for _ in 0..<200 {
        let known = try await harness.session.index?.tasks(inNote: note.id) ?? []
        if Set(known.map(\.task.source)) == expected { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    await harness.service.replan()
}

@MainActor
@Suite struct TaskNotificationScenarioTests {
    private var planFixture: String {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/ViewsVault/Tasks/Plan.md")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    // MARK: One-off and recurring tasks

    @Test func theFixturePlanGivesTheRemindersOfItsOpenTasks() async throws {
        // The reference day of the fixtures is Thursday 2026-12-10; the clock is 09:00 in Prague.
        let text = planFixture
        #expect(text.contains("Vynést bioodpad"))
        let harness = try await Harness(["Tasks/Plan.md": text], now: "2026-12-10 09:00")
        defer { harness.stop() }
        await harness.plan()
        let planned = harness.center.pending.map { ($0.reminder.text, $0.reminder.fireDate) }
        #expect(
            planned.map(\.0) == [
                "Objednat dlaždice", "Koupit semínka", "Postavit záhon", "Dvakrát stejný řádek", "Dvakrát stejný řádek",
                "Vynést bioodpad",
            ])
        #expect(
            planned.map(\.1) == [
                at("2026-12-10 18:00"), at("2026-12-11 08:00"), at("2026-12-12 10:00"), at("2026-12-14 08:00"),
                at("2026-12-14 08:00"),
                // `every week` at 08:00 has passed today: the next occurrence is the reminder.
                at("2026-12-17 08:00"),
            ])
        // The done, the cancelled and the ones without a date give nothing.
        #expect(!harness.center.pending.contains { ["Odeslat fakturu", "Zrušený úkol"].contains($0.reminder.text) })
    }

    @Test func aOneOffTaskRemindsAtItsTimeAndOnlyOnce() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 14:30\n"], now: "2026-12-11 09:00")
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-11 14:30")])
        // After the time the task is late: no reminder is planned for it any more.
        harness.clock.now = at("2026-12-11 14:31")
        await harness.service.replan()
        #expect(harness.center.pending.isEmpty)
    }

    @Test func doneOnARecurringTaskPlansTheNextOccurrence() async throws {
        let harness = try await Harness(["A.md": "- [ ] water @2026-12-11 08:00 every week\n"], now: "2026-12-11 07:00")
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-11 08:00")])
        // The reminder came at 08:00; the button is pressed at 08:05.
        harness.clock.now = at("2026-12-11 08:05")
        try await press(harness, .done, text: "water")
        #expect(
            try harness.read("A.md")
                == "- [ ] water @2026-12-18 08:00 every week\n- [x] water @2026-12-11 08:00 every week done:2026-12-11\n"
        )
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-18 08:00")])
        #expect(harness.center.pending.map(\.reminder.isLaterOccurrence) == [false])
    }

    @Test func doneOnADailyTaskRemindsAgainTomorrow() async throws {
        let harness = try await Harness(["A.md": "- [ ] pills @2026-12-11 08:00 every day\n"], now: "2026-12-11 07:00")
        defer { harness.stop() }
        await harness.plan()
        harness.clock.now = at("2026-12-11 08:01")
        try await press(harness, .done, text: "pills")
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-12 08:00")])
    }

    @Test func aRecurringTaskThatWasNotDoneRemindsOfTheNextOccurrence() async throws {
        let harness = try await Harness(["A.md": "- [ ] pills @2026-12-11 08:00 every day\n"], now: "2026-12-11 07:00")
        defer { harness.stop() }
        await harness.plan()
        harness.clock.now = at("2026-12-11 09:00")
        await harness.service.replan()
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-12 08:00")])
        #expect(harness.center.pending.map(\.reminder.isLaterOccurrence) == [true])
    }

    // MARK: Snooze and tomorrow

    @Test func snoozeMovesTheReminderToTheNewTime() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 08:30\n"], now: "2026-12-11 08:30")
        defer { harness.stop() }
        await harness.plan()
        #expect(
            harness.center.pending.map(\.reminder.fireDate)
                == [at("2026-12-11 08:30")].filter { $0 > harness.clock.now })
        harness.clock.now = at("2026-12-11 08:31")
        try await press(harness, .snooze, text: "call")
        #expect(try harness.read("A.md") == "- [ ] call @2026-12-11 09:31\n")
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-11 09:31")])
    }

    @Test func snoozeCanBeRepeated() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 08:30\n"], now: "2026-12-11 08:31")
        defer { harness.stop() }
        harness.service.preferences.snoozeMinutes = 15
        harness.service.attach(harness.session)
        try await press(harness, .snooze, text: "call")
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-11 08:46")])
        harness.clock.now = at("2026-12-11 08:47")
        try await press(harness, .snooze, text: "call")
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-11 09:02")])
    }

    @Test func snoozeOfARecurringTaskMovesOnlyThisOccurrence() async throws {
        let harness = try await Harness(["A.md": "- [ ] water @2026-12-11 08:00 every week\n"], now: "2026-12-11 08:01")
        defer { harness.stop() }
        harness.service.attach(harness.session)
        try await press(harness, .snooze, text: "water")
        #expect(try harness.read("A.md") == "- [ ] water @2026-12-11 09:01 every week\n")
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-11 09:01")])
    }

    @Test func tomorrowMovesTheReminderToTheNextDay() async throws {
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 08:30\n"], now: "2026-12-11 08:31")
        defer { harness.stop() }
        harness.service.attach(harness.session)
        try await press(harness, .tomorrow, text: "call")
        #expect(try harness.read("A.md") == "- [ ] call @2026-12-12 08:30\n")
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-12 08:30")])
    }

    @Test func tomorrowOfATaskWithoutATimeRemindsAtTheDefaultTime() async throws {
        let harness = try await Harness(["A.md": "- [ ] pay @2026-12-11\n"], now: "2026-12-11 09:00")
        defer { harness.stop() }
        harness.service.attach(harness.session)
        try await press(harness, .tomorrow, text: "pay")
        #expect(try harness.read("A.md") == "- [ ] pay @2026-12-12\n")
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-12 08:00")])
    }

    @Test func tomorrowAfterMidnightMeansTheNextCalendarDay() async throws {
        // 00:30 on the 12th: "tomorrow" is the 13th, not the day the task was due.
        let harness = try await Harness(["A.md": "- [ ] call @2026-12-11 23:00\n"], now: "2026-12-12 00:30")
        defer { harness.stop() }
        harness.service.attach(harness.session)
        try await press(harness, .tomorrow, text: "call")
        #expect(try harness.read("A.md") == "- [ ] call @2026-12-13 23:00\n")
    }

    // MARK: Time zones

    @Test func aTimeZoneChangeMovesTheInstantsOfARecurringTask() async throws {
        // 10:00 in Prague is 04:00 in New York. At home the occurrence of today (08:00) is over, away it is ahead.
        let harness = try await Harness(["A.md": "- [ ] pills @2026-12-11 08:00 every day\n"], now: "2026-12-11 10:00")
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-12 08:00")])
        harness.clock.zone = newYork
        harness.notifications.post(name: .NSSystemTimeZoneDidChange, object: nil)
        await harness.service.replan()
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-11 08:00", in: newYork)])
        #expect(harness.center.pending.map(\.reminder.isLaterOccurrence) == [false])
    }

    @Test func aTimeZoneChangeKeepsTheWallClockTimeOfADateOnlyTask() async throws {
        let harness = try await Harness(["A.md": "- [ ] pay @2026-12-12\n"], now: "2026-12-11 09:00")
        defer { harness.stop() }
        await harness.plan()
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-12 08:00")])
        harness.clock.zone = newYork
        await harness.service.replan()
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-12 08:00", in: newYork)])
    }

    @Test func buttonsUseTheTimeZoneOfTheDevice() async throws {
        // 14:30 in Prague is 08:30 in New York: snooze counts from the wall clock of the place the user is at.
        let harness = try await Harness(
            ["A.md": "- [ ] call @2026-12-11 08:00\n"], now: "2026-12-11 08:30", zone: newYork)
        defer { harness.stop() }
        harness.service.attach(harness.session)
        try await press(harness, .snooze, text: "call")
        #expect(try harness.read("A.md") == "- [ ] call @2026-12-11 09:30\n")
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2026-12-11 09:30", in: newYork)])
    }

    // MARK: Daylight saving time

    @Test func aReminderAfterTheSpringChangeKeepsItsWallClockTime() async throws {
        let harness = try await Harness(
            ["A.md": "- [ ] early @2027-03-28 08:00\n- [ ] eve @2027-03-27 08:00\n"], now: "2027-03-26 12:00")
        defer { harness.stop() }
        await harness.plan()
        let fires = harness.center.pending.map(\.reminder.fireDate)
        #expect(fires == [at("2027-03-27 08:00"), at("2027-03-28 08:00")])
        #expect(fires[1].timeIntervalSince(fires[0]) == 23 * 3600)
    }

    @Test func aDailyTaskIsDoneAcrossTheSpringChange() async throws {
        let harness = try await Harness(["A.md": "- [ ] pills @2027-03-27 08:00 every day\n"], now: "2027-03-27 08:01")
        defer { harness.stop() }
        harness.service.attach(harness.session)
        try await press(harness, .done, text: "pills")
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2027-03-28 08:00")])
        harness.clock.now = at("2027-03-28 08:01")
        try await press(harness, .done, text: "pills")
        #expect(harness.center.pending.map(\.reminder.fireDate) == [at("2027-03-29 08:00")])
        #expect(at("2027-03-28 08:00").timeIntervalSince(at("2027-03-27 08:00")) == 23 * 3600)
    }

    @Test func aSnoozeInTheRepeatedHourOfTheAutumnChangeStillRemindsLater() async throws {
        let now = "2026-10-25 02:30"
        let harness = try await Harness(["A.md": "- [ ] call @2026-10-25 02:00\n"], now: now)
        defer { harness.stop() }
        harness.service.attach(harness.session)
        try await press(harness, .snooze, text: "call")
        let fire = try #require(harness.center.pending.first?.reminder.fireDate)
        #expect(fire >= harness.clock.now.addingTimeInterval(3600))
    }
}

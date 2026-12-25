import Foundation
import Testing

@testable import TasksKit

/// Fixed time zones, so the tests give the same result on every machine.
private let prague = TimeZone(identifier: "Europe/Prague")!
private let newYork = TimeZone(identifier: "America/New_York")!

private func moment(_ text: String, in zone: TimeZone = prague) -> Date {
    let parts = text.split(whereSeparator: { "- :T".contains($0) }).compactMap { Int($0) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(
        from: DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: parts.count > 3 ? parts[3] : 0,
            minute: parts.count > 4 ? parts[4] : 0))!
}

private func candidate(
    _ line: String, id: String? = nil, path: String = "Tasks.md", number: Int = 0, locked: Bool = false
) -> ReminderCandidate {
    let task = TaskItem.parse(line: line)!
    return ReminderCandidate(
        id: id ?? "t\(number)", notePath: path, line: number, source: task.source, text: task.text,
        state: task.state, due: task.due, recurrence: task.recurrence, priority: task.priority, isLocked: locked)
}

private func plan(
    _ lines: [String], now: String, zone: TimeZone = prague, settings: ReminderSettings = .init()
) -> [PlannedReminder] {
    let candidates = lines.enumerated().map { candidate($1, number: $0) }
    return TaskReminderPlanner.plan(candidates, now: moment(now, in: zone), timeZone: zone, settings: settings)
}

@Suite struct TaskReminderPlannerTests {
    @Test func aDueTimeRemindsAtThatTime() {
        let result = plan(["- [ ] call @2026-12-11 14:30"], now: "2026-12-11 09:00")
        #expect(result.count == 1)
        #expect(result[0].fireDate == moment("2026-12-11 14:30"))
        #expect(result[0].text == "call")
    }

    @Test func aDueDateWithoutTimeRemindsAtTheDefaultTime() {
        let result = plan(["- [ ] pay @2026-12-12"], now: "2026-12-11 09:00")
        #expect(result.first?.fireDate == moment("2026-12-12 08:00"))
        let custom = ReminderSettings(defaultTime: TaskTime(hour: 7, minute: 15))
        #expect(
            plan(["- [ ] pay @2026-12-12"], now: "2026-12-11 09:00", settings: custom).first?.time.description
                == "07:15")
    }

    @Test func withoutADefaultTimeADateAloneRemindsOfNothing() {
        let settings = ReminderSettings(defaultTime: nil)
        let result = plan(
            ["- [ ] pay @2026-12-12", "- [ ] call @2026-12-12 10:00"], now: "2026-12-11 09:00", settings: settings)
        #expect(result.map(\.text) == ["call"])
    }

    @Test func pastTasksTasksWithoutDueAndFinishedTasksGiveNothing() {
        let result = plan(
            [
                "- [ ] late @2026-12-11 08:00", "- [ ] no date", "- [x] done @2026-12-20", "- [-] dropped @2026-12-20",
                "- [@] going @2026-12-20 10:00",
            ], now: "2026-12-11 09:00")
        #expect(result.map(\.text) == ["going"])
    }

    @Test func theRemindersAreInTimeOrder() {
        let result = plan(
            ["- [ ] c @2026-12-13", "- [ ] a @2026-12-11 10:00", "- [ ] b @2026-12-11 18:00"], now: "2026-12-11 09:00")
        #expect(result.map(\.text) == ["a", "b", "c"])
    }

    // MARK: Recurring tasks

    @Test func aRecurringTaskThatIsAheadKeepsItsDate() {
        let result = plan(["- [ ] water @2026-12-14 09:00 every week"], now: "2026-12-11 09:00")
        #expect(result.count == 1)
        #expect(result[0].fireDate == moment("2026-12-14 09:00"))
        #expect(!result[0].isLaterOccurrence)
    }

    @Test func aRecurringTaskThatIsBehindRemindsOfTheNearestOccurrenceOnly() {
        // Due every day since 1 December: the nearest occurrence is tomorrow at 09:00 (today's is over).
        let result = plan(["- [ ] stretch @2026-12-01 09:00 every day"], now: "2026-12-11 12:00")
        #expect(result.count == 1)
        #expect(result[0].fireDate == moment("2026-12-12 09:00"))
        #expect(result[0].isLaterOccurrence)
        // Before 09:00 it is today's one.
        let morning = plan(["- [ ] stretch @2026-12-01 09:00 every day"], now: "2026-12-11 07:00")
        #expect(morning[0].fireDate == moment("2026-12-11 09:00"))
    }

    @Test func monthlyRecurrenceKeepsTheEndOfTheMonth() {
        // 31 January every month: 28 February in 2027, 29 February in the leap year 2028, then 31 March.
        let ordinary = plan(["- [ ] rent @2027-01-31 every month"], now: "2027-02-10 12:00")
        #expect(ordinary[0].date == TaskDate(year: 2027, month: 2, day: 28))
        let leap = plan(["- [ ] rent @2028-01-31 every month"], now: "2028-02-10 12:00")
        #expect(leap[0].date == TaskDate(year: 2028, month: 2, day: 29))
        let march = plan(["- [ ] rent @2028-01-31 every month"], now: "2028-03-01 12:00")
        #expect(march[0].date == TaskDate(year: 2028, month: 3, day: 31))
    }

    @Test func anElapsedClampedOccurrenceKeepsTheOriginalDay() {
        // 28 February 2027 08:00 is over: the next one is 31 March, not 28 March.
        let monthly = plan(["- [ ] rent @2027-01-31 every month"], now: "2027-02-28 12:00")
        #expect(monthly[0].date == TaskDate(year: 2027, month: 3, day: 31))
        // 28 February 2027 is over: the leap day of 2028 is next.
        let yearly = plan(["- [ ] birthday @2024-02-29 every year"], now: "2027-02-28 12:00")
        #expect(yearly[0].date == TaskDate(year: 2028, month: 2, day: 29))
    }

    @Test func yearlyRecurrenceOnTheLeapDayGoesToTheLastDayOfFebruary() {
        let result = plan(["- [ ] birthday @2024-02-29 every year"], now: "2026-12-11 12:00")
        #expect(result[0].date == TaskDate(year: 2027, month: 2, day: 28))
        let leap = plan(["- [ ] birthday @2024-02-29 every year"], now: "2027-12-11 12:00")
        #expect(leap[0].date == TaskDate(year: 2028, month: 2, day: 29))
    }

    @Test func aRecurringTaskOnWeekdaysRemindsOnTheNextOne() {
        // 2026-12-11 is a Friday.
        let result = plan(["- [ ] gym @2026-12-07 18:00 every mon,thu"], now: "2026-12-11 12:00")
        #expect(result[0].date == TaskDate(year: 2026, month: 12, day: 14))
    }

    @Test func aTaskThatDoesNotRepeatIsNotMovedWhenItIsLate() {
        #expect(plan(["- [ ] once @2026-12-01 09:00"], now: "2026-12-11 12:00").isEmpty)
    }

    // MARK: Time zones

    @Test func aNewTimeZoneMovesTheInstantsAndKeepsTheWallClockTime() {
        let lines = ["- [ ] call @2026-12-11 14:30", "- [ ] pay @2026-12-12"]
        let now = moment("2026-12-11 09:00", in: prague)
        let home = TaskReminderPlanner.plan(
            lines.enumerated().map { candidate($1, number: $0) }, now: now, timeZone: prague)
        let away = TaskReminderPlanner.plan(
            lines.enumerated().map { candidate($1, number: $0) }, now: now, timeZone: newYork)
        #expect(home.map(\.time.description) == away.map(\.time.description))
        #expect(home.map(\.date) == away.map(\.date))
        #expect(home[0].fireDate == moment("2026-12-11 14:30", in: prague))
        #expect(away[0].fireDate == moment("2026-12-11 14:30", in: newYork))
        #expect(away[0].fireDate.timeIntervalSince(home[0].fireDate) == 6 * 3600)
    }

    @Test func aNewTimeZoneChangesWhatIsStillAhead() {
        // 08:00 has passed at 12:00 in Prague, but it is still ahead for a traveller in New York, where it is 06:00.
        let line = ["- [ ] call @2026-12-11 08:00"]
        let now = moment("2026-12-11 12:00", in: prague)  // 06:00 in New York
        #expect(
            TaskReminderPlanner.plan(line.enumerated().map { candidate($1, number: $0) }, now: now, timeZone: prague)
                .isEmpty)
        #expect(
            TaskReminderPlanner.plan(line.enumerated().map { candidate($1, number: $0) }, now: now, timeZone: newYork)
                .count == 1)
    }

    @Test func aReminderInTheHourSkippedByTheSummerTimeStillComes() {
        // 2027-03-28 02:30 does not exist in Prague.
        let result = plan(["- [ ] odd @2027-03-28 02:30"], now: "2027-03-27 12:00")
        #expect(result.count == 1)
        #expect(result[0].fireDate > moment("2027-03-27 12:00"))
        #expect(result[0].fireDate < moment("2027-03-28 05:00"))
    }

    // MARK: Limit and locked notes

    @Test func onlyTheNearestRemindersArePlanned() {
        var lines: [String] = []
        for day in 1...28 {
            lines.append("- [ ] a\(day) @2027-01-\(String(format: "%02d", day)) 09:00")
            lines.append("- [ ] b\(day) @2027-02-\(String(format: "%02d", day)) 09:00")
            lines.append("- [ ] c\(day) @2027-03-\(String(format: "%02d", day)) 09:00")
        }
        let result = plan(lines.reversed(), now: "2026-12-11 09:00")
        #expect(result.count == ReminderSettings.defaultLimit)
        #expect(result.first?.text == "a1")
        #expect(result.last?.text == "c4")  // 28 + 28 + 4 = 60
        #expect(result.map(\.fireDate) == result.map(\.fireDate).sorted())
        #expect(plan(lines, now: "2026-12-11 09:00", settings: ReminderSettings(limit: 5)).count == 5)
        #expect(plan(lines, now: "2026-12-11 09:00", settings: ReminderSettings(limit: 0)).isEmpty)
    }

    @Test func tasksOfLockedNotesAreNeverPlanned() {
        let candidates = [
            candidate("- [ ] secret @2026-12-12 10:00", id: "a", path: "Diary.md.n62lock", number: 0, locked: true),
            candidate("- [ ] open @2026-12-12 11:00", id: "b", path: "Plain.md", number: 0),
        ]
        let result = TaskReminderPlanner.plan(candidates, now: moment("2026-12-11 09:00"), timeZone: prague)
        #expect(result.map(\.text) == ["open"])
        #expect(!result.contains { $0.text.contains("secret") || $0.notePath.contains("Diary") })
    }

    @Test func oneTaskGivesOneReminder() {
        let twice = [
            candidate("- [ ] a @2026-12-12 10:00", id: "same"), candidate("- [ ] a @2026-12-12 10:00", id: "same"),
        ]
        #expect(TaskReminderPlanner.plan(twice, now: moment("2026-12-11 09:00"), timeZone: prague).count == 1)
    }
}

@Suite struct TaskReminderActionTests {
    private let context = ReminderActionContext(now: moment("2026-12-11 14:30"), timeZone: prague)

    private func apply(
        _ action: TaskReminderAction, _ note: String, line: Int, context: ReminderActionContext? = nil
    ) -> String? {
        let source = note.split(separator: "\n", omittingEmptySubsequences: false)[line]
        return action.apply(to: note, line: line, expectedSource: String(source), context: context ?? self.context)
    }

    @Test func doneMarksTheTaskAndStampsTheDate() {
        let note = "# Tasks\n- [ ] call @2026-12-11 14:30 #work\n- [ ] other\n"
        #expect(
            apply(.done, note, line: 1)
                == "# Tasks\n- [x] call @2026-12-11 14:30 #work done:2026-12-11\n- [ ] other\n")
    }

    @Test func doneOnARecurringTaskInsertsTheNextOccurrence() {
        let note = "- [ ] water @2026-12-11 09:00 every week ^w1\n"
        let result = apply(.done, note, line: 0)
        #expect(
            result
                == "- [ ] water @2026-12-18 09:00 every week\n- [x] water @2026-12-11 09:00 every week done:2026-12-11 ^w1\n"
        )
    }

    @Test func doneOnARecurringTaskAtTheEndOfTheMonthKeepsTheDay() {
        let note = "- [ ] rent @2028-01-31 every month\n"
        let now = ReminderActionContext(now: moment("2028-01-31 12:00"), timeZone: prague)
        #expect(apply(.done, note, line: 0, context: now)?.hasPrefix("- [ ] rent @2028-02-29 every month\n") == true)
    }

    @Test func snoozeMovesTheDueTimeAnHourAheadOfNow() {
        let note = "- [ ] call @2026-12-11 14:00\n"
        #expect(apply(.snooze, note, line: 0) == "- [ ] call @2026-12-11 15:30\n")
        // A task with a date only gets a time.
        #expect(apply(.snooze, "- [ ] call @2026-12-11\n", line: 0) == "- [ ] call @2026-12-11 15:30\n")
    }

    @Test func snoozeAfterMidnightMovesTheDate() {
        let late = ReminderActionContext(now: moment("2026-12-11 23:45"), timeZone: prague)
        #expect(
            apply(.snooze, "- [ ] call @2026-12-11 23:30\n", line: 0, context: late) == "- [ ] call @2026-12-12 00:45\n"
        )
    }

    @Test func snoozeUsesTheConfiguredLength() {
        let short = ReminderActionContext(now: moment("2026-12-11 14:30"), timeZone: prague, snooze: 600)
        #expect(
            apply(.snooze, "- [ ] call @2026-12-11 14:30\n", line: 0, context: short)
                == "- [ ] call @2026-12-11 14:40\n")
    }

    @Test func snoozeFollowsTheTimeZoneOfTheContext() {
        let away = ReminderActionContext(now: moment("2026-12-11 14:30"), timeZone: newYork)
        #expect(
            apply(.snooze, "- [ ] call @2026-12-11 14:30\n", line: 0, context: away) == "- [ ] call @2026-12-11 09:30\n"
        )
    }

    @Test func tomorrowMovesTheDateAndKeepsTheTime() {
        #expect(apply(.tomorrow, "- [ ] call @2026-12-11 09:00\n", line: 0) == "- [ ] call @2026-12-12 09:00\n")
        #expect(apply(.tomorrow, "- [ ] pay @2026-12-11\n", line: 0) == "- [ ] pay @2026-12-12\n")
        let newYear = ReminderActionContext(now: moment("2026-12-31 20:00"), timeZone: prague)
        #expect(apply(.tomorrow, "- [ ] pay @2026-12-31\n", line: 0, context: newYear) == "- [ ] pay @2027-01-01\n")
    }

    @Test func aTaskThatMovedIsFoundByItsSource() {
        let before = "- [ ] call @2026-12-11 14:30\n"
        let after = "New line at the top\n" + before
        #expect(
            TaskReminderAction.done.apply(
                to: after, line: 0, expectedSource: "- [ ] call @2026-12-11 14:30", context: context)
                == "New line at the top\n- [x] call @2026-12-11 14:30 done:2026-12-11\n")
    }

    @Test func nothingChangesWhenTheTaskIsGoneChangedOrAmbiguous() {
        let source = "- [ ] call @2026-12-11 14:30"
        #expect(
            TaskReminderAction.done.apply(
                to: "- [ ] call @2026-12-12\n", line: 0, expectedSource: source, context: context) == nil)
        #expect(
            TaskReminderAction.done.apply(
                to: "- [x] call @2026-12-11 14:30\n", line: 0, expectedSource: source, context: context) == nil)
        #expect(
            TaskReminderAction.done.apply(
                to: "\(source)\n\(source)\n", line: 5, expectedSource: source, context: context) == nil)
        #expect(TaskReminderAction.snooze.apply(to: "", line: 0, expectedSource: source, context: context) == nil)
    }

    /// Done on a reminder, `today` at 09:01; `reminded`: the date the reminder was about.
    private func done(_ line: String, today: String, reminded: String?) -> String? {
        TaskReminderAction.done.apply(
            to: line + "\n", line: 0, expectedSource: line,
            context: ReminderActionContext(
                now: moment(today + " 09:01"), timeZone: prague, occurrence: reminded.flatMap(TaskDate.init)))
    }

    private let weekly = "- [ ] water @2026-12-21 09:00 every week"

    @Test func theRemindedOccurrenceOfATaskThatIsBehindCountsAsDone() throws {
        let text = try #require(done(weekly, today: "2026-12-28", reminded: "2026-12-28"))
        #expect(
            text
                == "- [ ] water @2027-01-04 09:00 every week\n"
                + "- [x] water @2026-12-21 09:00 every week done:2026-12-28\n")
        // The line above is not what completing by hand inserts, and nothing says it was not moved there: it stays.
        let reopened = TaskItem.reopenRecurring(
            in: text, line: 1, to: .open, today: try #require(TaskDate("2026-12-28")))
        #expect(reopened == nil)
    }

    @Test func aTaskThatIsNotBehindOrHasNoRememberedDateGoesOnAsByHand() {
        let next = "- [ ] water @2026-12-28 09:00 every week\n"
        #expect(done(weekly, today: "2026-12-21", reminded: "2026-12-21")?.hasPrefix(next) == true)
        // Delivered by an older version.
        #expect(done(weekly, today: "2026-12-28", reminded: nil)?.hasPrefix(next) == true)
    }

    @Test func aReminderOfAnOlderOccurrenceLeavesTheOneOfTodayOpen() {
        let text = done(weekly, today: "2027-01-04", reminded: "2026-12-28")
        #expect(text?.hasPrefix("- [ ] water @2027-01-04 09:00 every week\n") == true)
    }

    @Test func theLastOccurrenceEndsTheSeriesAndAChangedTaskStays() {
        let last = "- [ ] water @2026-12-21 09:00 every week until 2026-12-28"
        #expect(
            done(last, today: "2026-12-28", reminded: "2026-12-28")
                == "- [x] water @2026-12-21 09:00 every week until 2026-12-28 done:2026-12-28\n")
        #expect(
            TaskReminderAction.done.apply(
                to: "- [ ] water @2026-12-29 every week\n", line: 0, expectedSource: weekly,
                context: ReminderActionContext(
                    now: moment("2026-12-28 09:01"), timeZone: prague, occurrence: TaskDate("2026-12-28"))) == nil)
    }

    @Test func aTaskInACodeBlockIsNotTouched() {
        let note = "```\n- [ ] call @2026-12-11 14:30\n```\n"
        #expect(
            TaskReminderAction.done.apply(
                to: note, line: 1, expectedSource: "- [ ] call @2026-12-11 14:30", context: context) == nil)
    }
}

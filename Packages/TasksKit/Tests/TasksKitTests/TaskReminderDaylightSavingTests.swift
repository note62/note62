import Foundation
import Testing

@testable import TasksKit

/// Reminders around the changes of the clocks (Europe/Prague: 2027-03-28 02:00 -> 03:00 and 2026-10-25 03:00 -> 02:00).
/// A due date and time is a wall-clock value, so it has to keep its wall-clock time on both sides of a change.
private let prague = TimeZone(identifier: "Europe/Prague")!

private func moment(_ text: String) -> Date {
    let parts = text.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = prague
    return calendar.date(
        from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]))!
}

private func plan(_ line: String, now: Date) -> [PlannedReminder] {
    let task = TaskItem.parse(line: line)!
    let candidate = ReminderCandidate(
        id: "t", notePath: "A.md", line: 0, source: task.source, text: task.text, state: task.state, due: task.due,
        recurrence: task.recurrence)
    return TaskReminderPlanner.plan([candidate], now: now, timeZone: prague)
}

private func wallClock(_ date: Date) -> DateComponents {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = prague
    return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
}

private func apply(_ action: TaskReminderAction, _ line: String, now: Date) -> String? {
    let context = ReminderActionContext(now: now, timeZone: prague)
    return action.apply(to: line + "\n", line: 0, expectedSource: line, context: context)
}

@Suite struct ReminderDaylightSavingTests {
    @Test func aWallClockTimeKeepsItsHourOnBothSidesOfTheSpringChange() throws {
        let now = moment("2027-03-26 12:00")
        let before = try #require(plan("- [ ] a @2027-03-27 08:00", now: now).first)
        let after = try #require(plan("- [ ] b @2027-03-29 08:00", now: now).first)
        #expect(wallClock(before.fireDate).hour == 8 && wallClock(after.fireDate).hour == 8)
        // 48 hours of the calendar are only 47 hours of the clock: the clocks went forward in between.
        #expect(after.fireDate.timeIntervalSince(before.fireDate) == 47 * 3600)
    }

    @Test func aWallClockTimeKeepsItsHourOnBothSidesOfTheAutumnChange() throws {
        let now = moment("2026-10-23 12:00")
        let before = try #require(plan("- [ ] a @2026-10-24 08:00", now: now).first)
        let after = try #require(plan("- [ ] b @2026-10-26 08:00", now: now).first)
        #expect(wallClock(before.fireDate).hour == 8 && wallClock(after.fireDate).hour == 8)
        #expect(after.fireDate.timeIntervalSince(before.fireDate) == 49 * 3600)
    }

    @Test func aTimeThatHappensTwiceRemindsOnce() throws {
        // 2026-10-25 02:30 is there twice (summer and winter time).
        let reminders = plan("- [ ] night @2026-10-25 02:30", now: moment("2026-10-24 12:00"))
        #expect(reminders.count == 1)
        let parts = wallClock(try #require(reminders.first).fireDate)
        #expect(parts.day == 25 && parts.hour == 2 && parts.minute == 30)
    }

    @Test func aWeeklyTaskKeepsItsWallClockTimeAcrossTheSpringChange() throws {
        // The occurrence in the note is over; the next one is on the first day after the change.
        let line = "- [ ] water @2027-03-22 08:00 every week"
        let reminder = try #require(plan(line, now: moment("2027-03-23 12:00")).first)
        #expect(reminder.date == TaskDate(year: 2027, month: 3, day: 29))
        #expect(reminder.fireDate == moment("2027-03-29 08:00"))
        #expect(reminder.isLaterOccurrence)
    }

    @Test func aWeeklyTaskKeepsItsWallClockTimeAcrossTheAutumnChange() throws {
        let line = "- [ ] water @2026-10-19 08:00 every week"
        let reminder = try #require(plan(line, now: moment("2026-10-20 12:00")).first)
        #expect(reminder.date == TaskDate(year: 2026, month: 10, day: 26))
        #expect(reminder.fireDate == moment("2026-10-26 08:00"))
    }

    @Test func aDailyTaskDoneOnTheDayOfTheChangeGetsTheNextDay() {
        let line = "- [ ] water @2027-03-28 08:00 every day"
        let result = apply(.done, line, now: moment("2027-03-28 08:05"))
        #expect(result?.hasPrefix("- [ ] water @2027-03-29 08:00 every day\n") == true)
    }

    @Test func tomorrowIsTheNextCalendarDayAlsoOnTheDayOfTheChange() {
        let line = "- [ ] call @2027-03-28 01:30"
        #expect(apply(.tomorrow, line, now: moment("2027-03-27 23:30")) == "- [ ] call @2027-03-28 01:30\n")
        // The day of the change has 23 hours; tomorrow is still the 29th.
        #expect(apply(.tomorrow, line, now: moment("2027-03-28 01:45")) == "- [ ] call @2027-03-29 01:30\n")
    }

    @Test func snoozeAcrossTheSkippedHourCountsRealTime() {
        // 01:45 + 1 h of real time is 03:45 on the clock: 02:45 does not exist.
        let line = "- [ ] call @2027-03-28 01:30"
        #expect(apply(.snooze, line, now: moment("2027-03-28 01:45")) == "- [ ] call @2027-03-28 03:45\n")
    }

    @Test func aSnoozeInTheRepeatedHourStillRemindsLater() throws {
        // 02:30 summer time + 1 h of real time is 02:30 winter time: the same wall-clock value, which the planner
        // reads as the first of the two instants, so the snoozed reminder would be in the past and never come.
        let now = moment("2026-10-25 02:30")
        let changed = try #require(apply(.snooze, "- [ ] call @2026-10-25 02:00", now: now))
        let reminder = try #require(plan(String(changed.dropLast()), now: now).first)
        #expect(reminder.fireDate >= now.addingTimeInterval(3600))
        #expect(reminder.fireDate <= now.addingTimeInterval(3 * 3600))
    }
}

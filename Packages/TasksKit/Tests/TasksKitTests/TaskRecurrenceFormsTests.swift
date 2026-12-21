import Foundation
import Testing

@testable import TasksKit

// The recurrence forms of #1031 (docs/07, "Opakování"): weekdays with an interval, workdays, `after done`, `until`
// and `<N>x`.

private func date(_ s: String) -> TaskDate { TaskDate(s)! }

private func recurrence(_ token: String) -> TaskRecurrence? {
    TaskItem.parse(line: "- [ ] a " + token)?.recurrence
}

private func next(_ token: String, after base: String, floor: String) -> String? {
    recurrence(token)?.nextOccurrence(after: date(base), notBefore: date(floor))?.description
}

private func complete(_ note: String, line: Int = 0, today: String) -> String? {
    TaskItem.completeRecurring(in: note, line: line, today: date(today))?.text
}

@Suite struct TaskRecurrenceFormsParseTests {
    @Test func everyFormRoundTrips() throws {
        let tokens = [
            "every 2 weeks on mon,thu", "every weekday", "every 3 months after done", "every week until 2027-06-30",
            "every week 10x", "every 2 weeks on fri after done until 2027-06-30", "every weekday after done 3x",
            "every mon,thu 5x", "every day after done",
        ]
        for token in tokens {
            let value = try #require(recurrence(token), "\(token)")
            #expect(value.token == token)
            #expect(recurrence(value.token) == value)
            let task = try #require(TaskItem.parse(line: "- [ ] water " + token + " #home"))
            #expect(task.text == "water")
            #expect(task.tags == ["home"])
        }
    }

    @Test func theValues() {
        #expect(recurrence("every 2 weeks on mon,thu") == .weekdays([.mon, .thu], weeks: 2))
        #expect(recurrence("every weekday") == TaskRecurrence(.workdays))
        #expect(
            recurrence("every 3 months after done")
                == TaskRecurrence(.interval(count: 3, unit: .month), afterDone: true))
        #expect(recurrence("every week until 2027-06-30")?.end == .until(date("2027-06-30")))
        #expect(recurrence("every week 10x")?.end == .count(10))
        #expect(recurrence("every week 10x")?.remaining == 10)
    }

    @Test func oneWeekWithDaysIsTheListOfDays() {
        #expect(recurrence("every week on mon,thu") == .weekdays([.mon, .thu]))
        #expect(recurrence("every 1 week on mon,thu") == .weekdays([.mon, .thu]))
        #expect(recurrence("every week on mon,thu")?.token == "every mon,thu")
    }

    @Test func caseDoesNotMatter() {
        let value = recurrence("Every 2 Weeks On Mon,Thu After Done Until 2027-06-30")
        #expect(
            value
                == TaskRecurrence(.weekdays([.mon, .thu], weeks: 2), afterDone: true, end: .until(date("2027-06-30"))))
        #expect(recurrence("EVERY WEEKDAY 3X")?.end == .count(3))
    }

    @Test func aMalformedPartStaysTextAndTheRuleBeforeItCounts() throws {
        // the line, the rule that still counts, the text that is left
        let cases: [String: (rule: String, text: String)] = [
            "every week until 2027-13-01": ("every week", "a until 2027-13-01"),
            "every week until soon": ("every week", "a until soon"),
            "every week 0x": ("every week", "a 0x"),
            "every week 12345x": ("every week", "a 12345x"),
            "every week 3xl": ("every week", "a 3xl"),
            "every day on mon": ("every day", "a on mon"),
            "every 2 weeks on time": ("every 2 weeks", "a on time"),
            "every week after": ("every week", "a after"),
        ]
        for (token, expected) in cases {
            let task = try #require(TaskItem.parse(line: "- [ ] a " + token))
            #expect(task.recurrence?.token == expected.rule, "\(token)")
            #expect(task.text == expected.text, "\(token)")
        }
    }

    @Test func weekdaysIsNotAForm() {
        #expect(recurrence("every weekdays") == nil)
    }

    @Test func untilAndCountDoNotGoTogether() throws {
        let task = try #require(TaskItem.parse(line: "- [ ] a every week until 2027-06-30 3x"))
        #expect(task.recurrence?.end == .until(date("2027-06-30")))
        #expect(task.text == "a 3x")
    }

    @Test func theOrderIsFixed() throws {
        let task = try #require(TaskItem.parse(line: "- [ ] a every week 3x after done"))
        #expect(task.recurrence == TaskRecurrence(.interval(count: 1, unit: .week), end: .count(3)))
        #expect(task.text == "a after done")
    }

    @Test func setRecurrenceWritesTheWholeToken() throws {
        var task = try #require(TaskItem.parse(line: "- [ ] water every week 3x @2026-12-21"))
        task.setRecurrence(.weekdays([.mon], weeks: 2))
        #expect(task.source == "- [ ] water every 2 weeks on mon @2026-12-21")
        task.setRecurrence(nil)
        #expect(task.source == "- [ ] water @2026-12-21")
    }
}

@Suite struct TaskRecurrenceFormsNextTests {
    @Test func weekdaysEveryOtherWeek() {
        // 2026-12-21 is a Monday
        let token = "every 2 weeks on mon,thu"
        #expect(next(token, after: "2026-12-21", floor: "2026-12-21") == "2026-12-24")
        #expect(next(token, after: "2026-12-24", floor: "2026-12-24") == "2027-01-04")
        #expect(next(token, after: "2026-12-27", floor: "2026-12-27") == "2027-01-04")  // a Sunday base
        // behind: the week of the floor is skipped when it is not one of the series
        #expect(next(token, after: "2026-12-21", floor: "2026-12-29") == "2027-01-04")
        #expect(next(token, after: "2026-12-21", floor: "2027-01-06") == "2027-01-07")
        #expect(next(token, after: "2026-12-21", floor: "2027-01-08") == "2027-01-18")
    }

    @Test func weekdaysWithAnIntervalAcrossMonthAndYearEnds() {
        #expect(next("every 3 weeks on fri", after: "2027-01-29", floor: "2027-01-29") == "2027-02-19")
        #expect(next("every 4 weeks on sun", after: "2028-02-06", floor: "2028-02-06") == "2028-03-05")
        #expect(next("every 52 weeks on wed", after: "2027-12-29", floor: "2027-12-29") == "2028-12-27")
    }

    @Test func workdays() {
        #expect(next("every weekday", after: "2026-12-25", floor: "2026-12-25") == "2026-12-28")  // Fri -> Mon
        #expect(next("every weekday", after: "2028-02-28", floor: "2028-02-28") == "2028-02-29")  // leap day
        #expect(next("every weekday", after: "2026-12-01", floor: "2026-12-26") == "2026-12-28")  // behind, Sat floor
        #expect(next("every weekday", after: "9999-12-31", floor: "9999-12-31") == nil)
    }

    @Test func theEndDoesNotChangeTheNextDate() {
        #expect(next("every week until 2026-12-01", after: "2026-12-21", floor: "2026-12-21") == "2026-12-28")
        #expect(recurrence("every week until 2027-01-01")?.allows(1, at: date("2027-01-01")) == true)
        #expect(recurrence("every week until 2027-01-01")?.allows(1, at: date("2027-01-02")) == false)
        #expect(recurrence("every week 3x")?.allows(2, at: date("2099-01-01")) == true)
        #expect(recurrence("every week 3x")?.allows(3, at: date("2027-01-01")) == false)
        #expect(recurrence("every week 3x")?.advanced(by: 1).end == .count(2))
        #expect(recurrence("every week 3x")?.series == .interval(count: 1, unit: .week))
    }
}

@Suite struct TaskRecurrenceFormsCompletionTests {
    @Test func afterDoneCountsFromTheDayOfCompletion() {
        #expect(
            complete("- [ ] filter @2026-10-01 every 3 months after done\n", today: "2026-12-21")
                == "- [ ] filter @2027-03-21 every 3 months after done\n"
                + "- [x] filter @2026-10-01 every 3 months after done done:2026-12-21\n")
        // done early: still from the day of completion, not from the due date
        #expect(
            complete("- [ ] filter @2027-01-15 every month after done\n", today: "2027-01-31")
                == "- [ ] filter @2027-02-28 every month after done\n"
                + "- [x] filter @2027-01-15 every month after done done:2027-01-31\n")
    }

    @Test func untilStopsTheSeries() throws {
        let note = "- [ ] bins @2026-12-21 09:00 every week until 2027-01-01\n"
        #expect(
            complete(note, today: "2026-12-21")
                == "- [ ] bins @2026-12-28 09:00 every week until 2027-01-01\n"
                + "- [x] bins @2026-12-21 09:00 every week until 2027-01-01 done:2026-12-21\n")
        let last = "- [ ] bins @2026-12-28 every week until 2027-01-01\n"
        #expect(complete(last, today: "2026-12-28") == nil)
        #expect(TaskItem.parse(line: last)?.nextDue(completedOn: date("2026-12-28")) == nil)
        // an occurrence exactly on the last day is still inserted
        #expect(complete("- [ ] a @2026-12-25 every week until 2027-01-01\n", today: "2026-12-25") != nil)
    }

    @Test func theCountGoesDown() {
        #expect(
            complete("- [ ] pill @2026-12-21 every weekday 10x\n", today: "2026-12-21")
                == "- [ ] pill @2026-12-22 every weekday 9x\n- [x] pill @2026-12-21 every weekday 10x done:2026-12-21\n"
        )
        #expect(complete("- [ ] pill @2026-12-21 every weekday 1x\n", today: "2026-12-21") == nil)
        #expect(
            complete("- [ ] pill @2026-12-21 every weekday 2x\n", today: "2026-12-21")?.hasPrefix(
                "- [ ] pill @2026-12-22 every weekday 1x\n") == true)
    }

    @Test func weekdaysWithAnIntervalBehindJumpToToday() {
        #expect(
            complete("- [ ] run @2026-12-03 every 2 weeks on mon,thu\n", today: "2026-12-21")
                == "- [ ] run @2026-12-28 every 2 weeks on mon,thu\n"
                + "- [x] run @2026-12-03 every 2 weeks on mon,thu done:2026-12-21\n")
    }

    @Test func reopeningTakesBackTheOccurrenceWithTheLowerCount() throws {
        let note = "# T\n- [ ] pill @2026-12-21 every week 3x ^p\n"
        let completed = try #require(TaskItem.completeRecurring(in: note, line: 1, today: date("2026-12-21")))
        #expect(
            completed.text
                == "# T\n- [ ] pill @2026-12-28 every week 2x\n- [x] pill @2026-12-21 every week 3x done:2026-12-21 ^p\n"
        )
        let reopened = TaskItem.reopenRecurring(
            in: completed.text, line: completed.completedLine, to: .open, today: date("2026-12-22"))
        #expect(reopened == note)
    }

    @Test func reopeningAfterDoneUsesTheDoneDate() {
        let note =
            "- [ ] filter @2027-03-21 every 3 months after done\n- [x] filter @2026-10-01 every 3 months after done done:2026-12-21\n"
        #expect(
            TaskItem.reopenRecurring(in: note, line: 1, to: .open, today: date("2027-01-05"))
                == "- [ ] filter @2026-10-01 every 3 months after done\n")
    }

    @Test func completingAgainDoesNotInsertASecondOccurrence() {
        let note = "- [ ] pill @2026-12-28 every week 2x\n- [ ] pill @2026-12-21 every week 3x\n"
        #expect(
            complete(note, line: 1, today: "2026-12-21")
                == "- [ ] pill @2026-12-28 every week 2x\n- [x] pill @2026-12-21 every week 3x done:2026-12-21\n")
    }

    @Test func theLastOccurrenceIsCompletedPlainlyFromANotification() {
        let note = "- [ ] pill @2026-12-11 09:00 every week 1x\n"
        let context = ReminderActionContext(now: Date(timeIntervalSince1970: 1_797_000_000), timeZone: .gmt)
        let today = TaskDate(context.now, in: .gmt)!
        #expect(
            TaskReminderAction.done.apply(to: note, line: 0, expectedSource: String(note.dropLast()), context: context)
                == "- [x] pill @2026-12-11 09:00 every week 1x done:\(today)\n")
    }
}

@Suite struct TaskRecurrenceFormsReminderTests {
    private let prague = TimeZone(identifier: "Europe/Prague")!

    private func moment(_ day: String, _ hour: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = prague
        let d = date(day)
        return calendar.date(from: DateComponents(year: d.year, month: d.month, day: d.day, hour: hour))!
    }

    private func plan(_ line: String, now: Date) -> [PlannedReminder] {
        let task = TaskItem.parse(line: line)!
        let candidate = ReminderCandidate(
            id: "t", notePath: "T.md", line: 0, source: task.source, text: task.text, state: task.state, due: task.due,
            recurrence: task.recurrence)
        return TaskReminderPlanner.plan([candidate], now: now, timeZone: prague)
    }

    @Test func workdaysOverTheChangeToSummerTime() throws {
        // 2027-03-28 (a Sunday) the clocks go forward in Prague
        let reminder = try #require(
            plan("- [ ] standup @2027-03-26 08:00 every weekday", now: moment("2027-03-26", 12)).first)
        #expect(reminder.date == date("2027-03-29"))
        #expect(reminder.fireDate == moment("2027-03-29", 8))
    }

    @Test func theEndOfTheSeriesGivesNoLaterReminder() {
        #expect(plan("- [ ] a @2027-03-26 08:00 every weekday until 2027-03-28", now: moment("2027-03-26", 12)).isEmpty)
        #expect(plan("- [ ] a @2027-03-26 08:00 every weekday 1x", now: moment("2027-03-26", 12)).isEmpty)
        #expect(plan("- [ ] a @2027-03-26 08:00 every weekday 2x", now: moment("2027-03-26", 12)).count == 1)
        // the occurrence in the note still reminds
        #expect(plan("- [ ] a @2027-03-27 08:00 every weekday 1x", now: moment("2027-03-26", 12)).count == 1)
    }

    @Test func afterDoneCountsFromToday() throws {
        let reminder = try #require(
            plan("- [ ] filter @2026-10-01 09:00 every month after done", now: moment("2026-12-21", 12)).first)
        #expect(reminder.date == date("2027-01-21"))
    }
}

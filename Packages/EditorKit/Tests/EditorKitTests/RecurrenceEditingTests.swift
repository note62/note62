import Foundation
import TasksKit
import Testing

@testable import EditorKit

private let start = TaskDate(year: 2026, month: 12, day: 21)!

private func recurrence(_ token: String) throws -> TaskRecurrence {
    let parsed = try #require(TaskItem.parse(line: "- [ ] a " + token)?.recurrence)
    #expect(parsed.token == token)
    return parsed
}

private func split(_ marked: String) -> (NSString, Int) {
    let caret = (marked as NSString).range(of: "‸").location
    return (marked.replacingOccurrences(of: "‸", with: "") as NSString, caret)
}

@Suite struct RecurrenceEditingTests {
    /// Every form of the grammar (docs/07), as the app writes it.
    static let forms = [
        "every day", "every 3 days", "every week", "every 2 weeks", "every month", "every 6 months", "every year",
        "every 2 years", "every mon,thu", "every thu,mon", "every 2 weeks on mon,thu", "every weekday",
        "every mon,tue,wed,thu,fri", "every 3 months after done", "every week until 2027-06-30", "every week 10x",
        "every 2 weeks on fri after done 5x", "every weekday after done until 2027-01-31", "every 9999 days 9999x",
    ]

    @Test(arguments: forms)
    func everyFormRoundTripsThroughTheEditor(_ token: String) throws {
        let original = try recurrence(token)
        let draft = RecurrenceDraft(original, start: start)
        #expect(draft.recurrence == original)
        #expect(draft.recurrence?.token == token)
    }

    @Test func theEditorStateOfEachKindOfRule() throws {
        let weekly = RecurrenceDraft(
            try recurrence("every 2 weeks on thu,mon after done until 2027-06-30"), start: start)
        #expect(weekly.interval == 2)
        #expect(weekly.unit == .week)
        #expect(weekly.weekdays == [.mon, .thu])
        #expect(weekly.afterDone)
        #expect(weekly.endKind == .onDate)
        #expect(weekly.endDate == TaskDate(year: 2027, month: 6, day: 30))

        let workdays = RecurrenceDraft(try recurrence("every weekday 3x"), start: start)
        #expect(workdays.interval == 1)
        #expect(workdays.weekdays == [.mon, .tue, .wed, .thu, .fri])
        #expect(workdays.endKind == .afterCount)
        #expect(workdays.endCount == 3)

        let months = RecurrenceDraft(try recurrence("every 6 months"), start: start)
        #expect(months.interval == 6)
        #expect(months.unit == .month)
        #expect(months.weekdays.isEmpty)
        #expect(!months.afterDone)
        #expect(months.endKind == .never)
        // The defaults of the end: three months after the due date, ten times.
        #expect(months.endDate == TaskDate(year: 2027, month: 3, day: 21))
        #expect(months.endCount == 10)

        let none = RecurrenceDraft(nil, start: start)
        #expect(none.recurrence?.token == "every week")
    }

    @Test func changesInTheEditorGiveTheTokens() throws {
        var draft = RecurrenceDraft(try recurrence("every week"), start: start)
        draft.toggle(.thu)
        draft.toggle(.mon)
        #expect(draft.recurrence?.token == "every mon,thu")
        draft.interval = 2
        #expect(draft.recurrence?.token == "every 2 weeks on mon,thu")
        draft.afterDone = true
        draft.endKind = .afterCount
        draft.endCount = 4
        #expect(draft.recurrence?.token == "every 2 weeks on mon,thu after done 4x")
        draft.endKind = .onDate
        draft.endDate = TaskDate(year: 2027, month: 1, day: 31)!
        #expect(draft.recurrence?.token == "every 2 weeks on mon,thu after done until 2027-01-31")
        // The days only count for weeks.
        draft.unit = .month
        #expect(draft.recurrence?.token == "every 2 months after done until 2027-01-31")
        draft.unit = .week
        draft.toggle(.mon)
        draft.toggle(.thu)
        draft.endKind = .never
        draft.afterDone = false
        #expect(draft.recurrence?.token == "every 2 weeks")
        // Numbers the grammar does not take give no recurrence.
        draft.interval = 0
        #expect(draft.recurrence == nil)
        draft.interval = 10000
        #expect(draft.recurrence == nil)
        draft.interval = 1
        draft.endKind = .afterCount
        draft.endCount = 0
        #expect(draft.recurrence == nil)
    }

    @Test func changedDaysAreWrittenMondayFirstAndWorkdaysStayAWeekday() throws {
        var reordered = RecurrenceDraft(try recurrence("every thu,mon"), start: start)
        reordered.toggle(.sun)
        #expect(reordered.recurrence?.token == "every mon,thu,sun")

        var workdays = RecurrenceDraft(try recurrence("every weekday"), start: start)
        workdays.endKind = .afterCount
        #expect(workdays.recurrence?.token == "every weekday 10x")
        workdays.toggle(.fri)
        #expect(workdays.recurrence?.token == "every mon,tue,wed,thu 10x")
        workdays.toggle(.fri)
        #expect(workdays.recurrence?.token == "every weekday 10x")
        workdays.interval = 2
        #expect(workdays.recurrence?.token == "every 2 weeks on mon,tue,wed,thu,fri 10x")
    }

    @Test func quickChoicesGiveTheirTokens() throws {
        let tokens = RecurrenceQuickChoice.allCases.map { $0.recurrence?.token }
        #expect(tokens == [nil, "every day", "every weekday", "every week", "every month", "every year", nil])
        for choice in RecurrenceQuickChoice.allCases where choice != .custom {
            #expect(RecurrenceQuickChoice.choice(for: choice.recurrence) == choice)
        }
        #expect(RecurrenceQuickChoice.choice(for: try recurrence("every 2 weeks")) == .custom)
        #expect(RecurrenceQuickChoice.choice(for: try recurrence("every week 3x")) == .custom)
        #expect(RecurrenceQuickChoice.choice(for: try recurrence("every mon,tue,wed,thu,fri")) == .custom)
    }

    // MARK: Preview

    /// The due dates that completing the task on each due date writes, by the engine of `TasksKit`.
    private func completions(of token: String, from due: TaskDate, limit: Int) -> [TaskDate] {
        var text = "- [ ] a @\(due) \(token)"
        var day = due
        var result: [TaskDate] = []
        for _ in 0..<limit {
            guard let completion = TaskItem.completeRecurring(in: text, line: 0, today: day) else { break }
            result.append(completion.nextDue.date)
            day = completion.nextDue.date
            text =
                TaskItem.parse(line: completion.text.components(separatedBy: "\n")[completion.openLine])?.source
                ?? ""
        }
        return result
    }

    @Test(arguments: forms + ["every month 2x", "every day until 2026-12-23", "every month 1x"])
    func thePreviewMatchesTheEngine(_ token: String) throws {
        let parsed = try recurrence(token)
        for due in [start, TaskDate(year: 2027, month: 1, day: 31)!, TaskDate(year: 2028, month: 2, day: 29)!] {
            #expect(parsed.preview(after: due) == completions(of: token, from: due, limit: 3), "\(token) \(due)")
        }
        #expect(parsed.preview(after: start, limit: 0).isEmpty)
    }

    @Test func thePreviewStopsAtTheEnd() throws {
        #expect(try recurrence("every month 2x").preview(after: start) == [TaskDate(year: 2027, month: 1, day: 21)!])
        #expect(try recurrence("every month 1x").preview(after: start).isEmpty)
        #expect(
            try recurrence("every day until 2026-12-23").preview(after: start) == [
                TaskDate(year: 2026, month: 12, day: 22)!, TaskDate(year: 2026, month: 12, day: 23)!,
            ])
    }

    // MARK: Editing a line

    @Test func aClickOnTheRecurrenceOpensThePickerWithItsValues() throws {
        let (text, caret) = split("- [ ] a @2026-12-24 09:30 every 2 we‸eks on mon after done #x")
        let context = try #require(DatePicking.context(in: text, caret: caret))
        #expect(context.origin == .recurrence)
        #expect(text.substring(with: context.range) == "every 2 weeks on mon after done")
        let value = DatePicking.startValue(for: context, today: start)
        #expect(value.date == TaskDate(year: 2026, month: 12, day: 24))
        #expect(value.time == TaskTime(hour: 9, minute: 30))
        #expect(value.recurrence?.token == "every 2 weeks on mon after done")
        // Not on a task, and outside the token: no picker for the recurrence.
        #expect(DatePicking.recurrenceContext(in: "- a every week", at: 6) == nil)
        #expect(DatePicking.recurrenceContext(in: "- [ ] a every week", at: 6) == nil)
        #expect(DatePicking.recurrenceContext(in: "- [ ] a every week", at: 18) != nil)
    }

    @Test func confirmingReplacesTheTokenAndNeverAddsASecondOne() throws {
        let line = "- [ ] a @2026-12-24 every week #x ^id"
        let (text, caret) = split("- [ ] a @2026-12-24 eve‸ry week #x ^id")
        let context = try #require(DatePicking.recurrenceContext(in: text, at: caret))
        var value = DatePicking.startValue(for: context, today: start)
        value.recurrence = try recurrence("every 2 weeks on mon,thu 5x")
        let edit = try #require(DatePicking.edit(applying: value, in: context, text: text, today: start))
        let result = edit.applying(to: line)
        #expect(result == "- [ ] a @2026-12-24 every 2 weeks on mon,thu 5x #x ^id")
        #expect(result.components(separatedBy: "every").count == 2)
        #expect(edit.selection.location == ("- [ ] a @2026-12-24 every 2 weeks on mon,thu 5x" as NSString).length)

        // "Don't repeat" removes it.
        value.recurrence = nil
        let removed = try #require(DatePicking.edit(applying: value, in: context, text: text, today: start))
        #expect(removed.applying(to: line) == "- [ ] a @2026-12-24 #x ^id")

        // Unchanged: nothing to do.
        value.recurrence = try recurrence("every week")
        #expect(DatePicking.edit(applying: value, in: context, text: text, today: start) == nil)

        // The picker opened from the date replaces the token too.
        let (dated, at) = split("- [ ] a @2026-12-24‸ every week #x")
        let fromDate = try #require(DatePicking.existingContext(in: dated, at: at))
        var other = DatePicking.startValue(for: fromDate, today: start)
        other.recurrence = RecurrenceQuickChoice.weekdays.recurrence
        let replaced = try #require(DatePicking.edit(applying: other, in: fromDate, text: dated))
        #expect(replaced.applying(to: dated as String) == "- [ ] a @2026-12-24 every weekday #x")
    }

    @Test func aTaskWithoutADueDateGetsOneOnlyWhenADayWasChosen() throws {
        let (text, caret) = split("- [ ] a every‸ week")
        let context = try #require(DatePicking.recurrenceContext(in: text, at: caret))
        var value = DatePicking.startValue(for: context, today: start)
        #expect(value.date == start)
        value.recurrence = RecurrenceQuickChoice.monthly.recurrence
        let kept = try #require(DatePicking.edit(applying: value, in: context, text: text, today: start))
        #expect(kept.applying(to: text as String) == "- [ ] a every month")
        value.date = TaskDate(year: 2026, month: 12, day: 28)!
        let dated = try #require(DatePicking.edit(applying: value, in: context, text: text, today: start))
        #expect(dated.applying(to: text as String) == "- [ ] a every month @2026-12-28")
    }

    @Test func theTextOfAReferenceLinkIsNoRecurrence() throws {
        let (label, inLabel) = split("- [ ] Read [meeting ev‸ery week notes][ref]\n\n[ref]: /url")
        #expect(DatePicking.recurrenceContext(in: label, at: inLabel) == nil)

        let marked = "x\r\n- [ ] Read [every week][ref] every mo‸nth\r\n\r\n[ref]: /url"
        let (text, caret) = split(marked)
        let context = try #require(DatePicking.recurrenceContext(in: text, at: caret))
        #expect(text.substring(with: context.range) == "every month")
        var value = DatePicking.startValue(for: context, today: start)
        value.recurrence = RecurrenceQuickChoice.yearly.recurrence
        let edit = try #require(DatePicking.edit(applying: value, in: context, text: text, today: start))
        #expect(edit.applying(to: text as String) == "x\r\n- [ ] Read [every week][ref] every year\r\n\r\n[ref]: /url")
        let labelAt = text.range(of: "every week").location + 2
        #expect(DatePicking.recurrenceContext(in: text, at: labelAt) == nil)
    }
}

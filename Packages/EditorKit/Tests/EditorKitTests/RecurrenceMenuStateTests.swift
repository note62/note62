import Foundation
import TasksKit
import Testing

@testable import EditorKit

private let start = TaskDate(year: 2026, month: 12, day: 21)!

private func recurrence(_ token: String) throws -> TaskRecurrence {
    try #require(TaskItem.parse(line: "- [ ] a " + token)?.recurrence)
}

/// The Repeat menu of a task row (task views, the `tasks` block, iOS): what it checks for each form of the grammar,
/// and what the custom editor opens with.
@Suite struct RecurrenceMenuStateTests {
    static let quickForms: [(String, RecurrenceQuickChoice)] = [
        ("every day", .daily), ("every weekday", .weekdays), ("every week", .weekly), ("every month", .monthly),
        ("every year", .yearly), ("Every Week", .weekly), ("EVERY DAY", .daily), ("every Weekday", .weekdays),
    ]

    @Test func noRecurrenceChecksDontRepeat() {
        let state = RecurrenceMenuState(nil)
        #expect(state.current == .none)
        #expect(state.isChecked(.none))
        #expect(state.handWritten == nil)
        #expect(RecurrenceQuickChoice.allCases.filter(state.isChecked) == [.none])
    }

    @Test func aQuickFormChecksItsChoiceOnly() throws {
        for (token, choice) in Self.quickForms {
            let state = RecurrenceMenuState(try recurrence(token))
            #expect(state.current == choice, "\(token)")
            #expect(RecurrenceQuickChoice.allCases.filter(state.isChecked) == [choice], "\(token)")
            #expect(state.handWritten == nil, "\(token)")
        }
    }

    /// Every other form is written by hand: it is the one checked entry, "Custom…" is not checked, and the editor
    /// opens with exactly that rule.
    @Test(arguments: RecurrenceEditingTests.forms.filter { token in !quickForms.contains { $0.0 == token } })
    func aHandWrittenFormIsCheckedAsItsOwnEntry(_ token: String) throws {
        let parsed = try recurrence(token)
        let state = RecurrenceMenuState(parsed)
        #expect(state.current == .custom)
        #expect(state.handWritten == parsed)
        #expect(RecurrenceQuickChoice.allCases.filter(state.isChecked).isEmpty)
        #expect(RecurrenceDraft(state.recurrence, start: start).recurrence?.token == token)
    }

    @Test func extraFormsTheEngineReads() throws {
        for token in ["Every 2 Weeks On Mon,Thu", "every 2 days after done", "every month 3x", "every sun"] {
            let parsed = try recurrence(token)
            let state = RecurrenceMenuState(parsed)
            #expect(state.current == .custom, "\(token)")
            #expect(state.handWritten == parsed, "\(token)")
            #expect(RecurrenceDraft(parsed, start: start).recurrence == parsed, "\(token)")
        }
    }

    /// The menus write the recurrence of a quick choice through `TaskItem.setRecurrence`: replaced, never a second
    /// token, and removed by "Don't Repeat".
    @Test func aQuickChoiceIsWrittenThroughSetRecurrence() throws {
        var item = try #require(TaskItem.parse(line: "- [ ] pay rent @2026-12-21 every 2 weeks on mon,thu #home"))
        item.setRecurrence(RecurrenceQuickChoice.monthly.recurrence)
        #expect(item.source == "- [ ] pay rent @2026-12-21 every month #home")
        item.setRecurrence(RecurrenceQuickChoice.weekdays.recurrence)
        #expect(item.source == "- [ ] pay rent @2026-12-21 every weekday #home")
        #expect(RecurrenceMenuState(TaskItem.parse(line: item.source)?.recurrence).current == .weekdays)
        item.setRecurrence(RecurrenceQuickChoice.none.recurrence)
        #expect(item.source == "- [ ] pay rent @2026-12-21 #home")
        #expect(RecurrenceQuickChoice.custom.recurrence == nil)
    }

    @Test func customGivesADueDateOnlyWhenOneWasChosen() throws {
        let later = try #require(start.adding(days: 3))
        let nine = TaskTime(hour: 9, minute: 0)
        let existing = TaskDue(date: later)
        func due(_ date: TaskDate, _ time: TaskTime? = nil, _ current: TaskDue?) -> TaskDue? {
            RecurrenceMenuState.due(for: DatePickerValue(date: date, time: time), replacing: current, today: start)
        }
        #expect(due(start, nil, nil) == nil)
        #expect(due(start, nine, nil) == TaskDue(date: start, time: nine))
        #expect(due(later, nil, nil) == TaskDue(date: later))
        #expect(due(start, nil, existing) == TaskDue(date: start))
        #expect(due(later, nine, existing) == TaskDue(date: later, time: nine))
    }

    @Test func theChoicesHaveTitles() {
        #expect(RecurrenceQuickChoice.repeating == [.daily, .weekdays, .weekly, .monthly, .yearly])
        for choice in RecurrenceQuickChoice.allCases {
            #expect(choice.title != "recurrence.quick.\(choice)")
        }
    }
}

import Foundation
import TasksKit
import Testing

@testable import EditorKit

private let start = TaskDate(year: 2026, month: 12, day: 21)!

private func recurrence(_ token: String) throws -> TaskRecurrence {
    try #require(TaskItem.parse(line: "- [ ] a " + token)?.recurrence)
}

/// The state of the date sheet of iOS: the Repeat row and the custom editor for every form of the grammar.
@Suite struct DateSheetStateTests {
    private func sheet(_ token: String?, openEditor: Bool = false) throws -> DateSheetState {
        let value = DatePickerValue(date: start, recurrence: try token.map(recurrence))
        return DateSheetState(value: value, allowsRecurrence: true, openEditor: openEditor)
    }

    @Test func aQuickFormShowsItsChoiceWithTheEditorClosed() throws {
        for (token, choice) in RecurrenceMenuStateTests.quickForms {
            let state = try sheet(token)
            #expect(state.choice == choice, "\(token)")
            #expect(state.draft == nil, "\(token)")
            #expect(state.value?.recurrence == (try recurrence(token)), "\(token)")
        }
        let none = try sheet(nil)
        #expect(none.choice == .none && none.draft == nil && none.value?.recurrence == nil)
    }

    /// A form written by hand opens the editor filled in, and "Set" without a change writes it exactly as it was.
    @Test(
        arguments: RecurrenceEditingTests.forms.filter { token in
            !RecurrenceMenuStateTests.quickForms.contains { $0.0 == token }
        })
    func aHandWrittenFormOpensTheEditorFilledIn(_ token: String) throws {
        let state = try sheet(token)
        #expect(state.choice == .custom)
        #expect(state.draft == RecurrenceDraft(try recurrence(token), start: start))
        #expect(state.value?.recurrence?.token == token)
        #expect(state.summary?.text.isEmpty == false)
    }

    @Test func customFromTheMenuOpensTheEditorWithTheQuickRule() throws {
        let state = try sheet("every month", openEditor: true)
        #expect(state.choice == .custom)
        #expect(state.draft?.unit == .month && state.draft?.interval == 1)
        #expect(state.value?.recurrence?.token == "every month")
        let empty = try sheet(nil, openEditor: true)
        #expect(empty.value?.recurrence?.token == "every week")
    }

    @Test func editingAndQuickChoices() throws {
        var state = try sheet("every 2 weeks on mon,thu")
        state.editDraft { $0.interval = 0 }
        #expect(!state.isValid && state.value == nil)
        // The last valid recurrence stays until the number is valid again.
        #expect(state.recurrence?.token == "every 2 weeks on mon,thu")
        state.editDraft { $0.interval = 3 }
        state.editDraft { $0.endKind = .afterCount }
        #expect(state.value?.recurrence?.token == "every 3 weeks on mon,thu 10x")
        state.choose(.weekdays)
        #expect(state.draft == nil && state.choice == .weekdays)
        #expect(state.value?.recurrence?.token == "every weekday")
        state.choose(.none)
        #expect(state.value?.recurrence == nil)
    }

    @Test func aDateWithoutATaskHasNoRepeat() throws {
        let value = DatePickerValue(date: start, recurrence: try recurrence("every 2 weeks"))
        var state = DateSheetState(value: value, allowsRecurrence: false, openEditor: true)
        state.choose(.daily)
        #expect(state.draft == nil && state.value?.recurrence == nil)
    }
}

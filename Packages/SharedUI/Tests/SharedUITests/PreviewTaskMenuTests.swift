import EditorKit
import PreviewKit
import TasksKit
import Testing
import ViewsKit

@testable import SharedUI

/// What the context menu of the preview checks for a task, and the change each choice makes.
@Suite struct PreviewTaskMenuTests {
    private let today = TaskDate(year: 2026, month: 12, day: 13)!

    private func task(_ line: String) throws -> TaskItem { try #require(TaskItem.parse(line: line)) }

    private func details(_ line: String) -> PreviewTaskDetails {
        guard let item = TaskItem.parse(line: line) else {
            Issue.record("not a task: \(line)")
            return PreviewTaskDetails()
        }
        return PreviewTaskMenuModel.details(of: item, today: today)
    }

    @Test func aTaskWithoutTokensChecksNone() {
        #expect(details("- [ ] a") == PreviewTaskDetails())
    }

    @Test func priorityAndQuickRepeatAreRead() {
        let value = details("- [ ] a !!! every month")
        #expect(value.priority == .high && value.recurrence == .monthly && value.customRecurrence == nil)
        #expect(details("- [ ] a ! every day").priority == .low)
        #expect(details("- [ ] a !! every year").recurrence == .yearly)
        #expect(details("- [ ] a every weekday").recurrence == .weekdays)
        #expect(details("- [ ] a Every Week").recurrence == .weekly)
    }

    @Test func aRepeatThatIsNoPresetIsCustomAndLocalized() {
        let weeks = details("- [ ] a every 2 weeks")
        #expect(weeks.recurrence == .none && weeks.customRecurrence?.isEmpty == false)
        #expect(details("- [ ] a every mon,thu").customRecurrence != nil)
    }

    @Test func theDueDateIsMatchedToTheQuickChoices() {
        #expect(details("- [ ] a").due == PreviewTaskDue.none)
        #expect(details("- [ ] a @2026-12-13").due == .today)
        #expect(details("- [ ] a @2026-12-14 09:30").due == .tomorrow)
        #expect(details("- [ ] a @2026-12-20").due == .nextWeek)
        #expect(details("- [ ] a @2026-12-21").due == nil)
    }

    @Test func choicesMapToTheTaskChanges() throws {
        let item = try task("- [ ] a @2026-12-01 18:00")
        func change(_ value: PreviewTaskChange) -> TaskChange {
            PreviewTaskMenuModel.change(value, of: item, today: today)
        }
        #expect(change(.priority(.none)) == .setPriority(nil))
        #expect(change(.priority(.medium)) == .setPriority(.medium))
        #expect(change(.recurrence(.none)) == .setRecurrence(nil))
        #expect(change(.recurrence(.weekly)) == .setRecurrence(.interval(count: 1, unit: .week)))
        #expect(change(.recurrence(.yearly)) == .setRecurrence(.interval(count: 1, unit: .year)))
        #expect(change(.recurrence(.weekdays)) == .setRecurrence(TaskRecurrence(.workdays)))
        // "Custom…" opens the editor; as a change it keeps what the task has.
        #expect(change(.recurrence(.custom)) == .setRecurrence(nil))
        let custom = try task("- [ ] a every 2 weeks")
        #expect(
            PreviewTaskMenuModel.change(.recurrence(.custom), of: custom, today: today)
                == .setRecurrence(custom.recurrence))
        #expect(change(.due(.none)) == .setDue(nil))
        // The time of the day stays.
        let time = TaskTime(hour: 18, minute: 0)
        #expect(change(.due(.today)) == .setDue(TaskDue(date: today, time: time)))
        #expect(change(.due(.tomorrow)) == .setDue(TaskDue(date: today.adding(days: 1)!, time: time)))
        #expect(change(.due(.nextWeek)) == .setDue(TaskDue(date: today.adding(days: 7)!, time: time)))
    }

    @Test func everyQuickChoiceRoundTripsThroughTheMenu() throws {
        for recurrence in RecurrenceQuickChoice.repeating.compactMap(\.recurrence) {
            let item = try task("- [ ] a \(recurrence.token)")
            let shown = PreviewTaskMenuModel.details(of: item, today: today)
            #expect(shown.recurrence != .none && shown.customRecurrence == nil)
            let change = PreviewTaskMenuModel.change(.recurrence(shown.recurrence), of: item, today: today)
            #expect(change == .setRecurrence(recurrence))
        }
    }

    // MARK: the task is read in the context of the note

    private let referenceLine = "- [ ] Read [meeting @2026-12-24 09:30 notes][ref] @2026-12-25 16:00"

    @Test func aReferenceLinkOfTheNoteKeepsItsTokensOutOfTheTask() throws {
        let note = "# T\n\n\(referenceLine)\n\n[ref]: https://example.com\n"
        let found = try #require(PreviewTaskMenuModel.locate(line: 2, source: referenceLine, in: note))
        let expected = TaskDue(date: TaskDate(year: 2026, month: 12, day: 25)!, time: TaskTime(hour: 16, minute: 0))
        #expect(found.due == expected)
        // On the line alone the label is not defined, so the first date would be read.
        let alone = try task(referenceLine)
        #expect(alone.due?.time == TaskTime(hour: 9, minute: 30))
        let change = PreviewTaskMenuModel.change(.due(.today), of: found, today: today)
        #expect(change == .setDue(TaskDue(date: today, time: TaskTime(hour: 16, minute: 0))))
    }

    @Test func aMovedLineIsFoundByItsSourceAndAnAmbiguousOrMissingOneIsNot() {
        let note = "new\n- [ ] a\n- [ ] b\n- [ ] b\n"
        #expect(PreviewTaskMenuModel.locate(line: 0, source: "- [ ] a", in: note)?.lineNumber == 1)
        #expect(PreviewTaskMenuModel.locate(line: 3, source: "- [ ] b", in: note)?.lineNumber == 3)
        #expect(PreviewTaskMenuModel.locate(line: 0, source: "- [ ] b", in: note) == nil)
        #expect(PreviewTaskMenuModel.locate(line: 1, source: "- [ ] gone", in: note) == nil)
    }
}

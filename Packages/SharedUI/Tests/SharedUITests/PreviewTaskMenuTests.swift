import PreviewKit
import TasksKit
import Testing
import ViewsKit

@testable import SharedUI

/// What the context menu of the preview checks for a task, and the change each choice makes.
@Suite struct PreviewTaskMenuTests {
    private let today = TaskDate(year: 2026, month: 12, day: 13)!

    private func task(_ line: String) throws -> TaskItem { try #require(TaskItem.parse(line: line)) }

    private func details(_ line: String) throws -> PreviewTaskDetails {
        PreviewTaskMenuModel.details(of: try task(line), today: today)
    }

    @Test func aTaskWithoutTokensChecksNone() throws {
        #expect(try details("- [ ] a") == PreviewTaskDetails())
    }

    @Test func priorityAndPresetRepeatAreRead() throws {
        let value = try details("- [ ] a !!! every month")
        #expect(value.priority == .high && value.recurrence == .month && value.customRecurrence == nil)
        #expect(try details("- [ ] a ! every day").priority == .low)
        #expect(try details("- [ ] a !! every year").recurrence == .year)
    }

    @Test func aRepeatThatIsNoPresetIsCustomAndLocalized() throws {
        let weeks = try details("- [ ] a every 2 weeks")
        #expect(weeks.recurrence == .none && weeks.customRecurrence?.isEmpty == false)
        #expect(try details("- [ ] a every mon,thu").customRecurrence != nil)
    }

    @Test func theDueDateIsMatchedToTheQuickChoices() throws {
        #expect(try details("- [ ] a").due == PreviewTaskDue.none)
        #expect(try details("- [ ] a @2026-12-13").due == .today)
        #expect(try details("- [ ] a @2026-12-14 09:30").due == .tomorrow)
        #expect(try details("- [ ] a @2026-12-20").due == .nextWeek)
        #expect(try details("- [ ] a @2026-12-21").due == nil)
    }

    @Test func choicesMapToTheTaskChanges() throws {
        let item = try task("- [ ] a @2026-12-01 18:00")
        func change(_ value: PreviewTaskChange) -> TaskChange {
            PreviewTaskMenuModel.change(value, of: item, today: today)
        }
        #expect(change(.priority(.none)) == .setPriority(nil))
        #expect(change(.priority(.medium)) == .setPriority(.medium))
        #expect(change(.recurrence(.none)) == .setRecurrence(nil))
        #expect(change(.recurrence(.week)) == .setRecurrence(.interval(count: 1, unit: .week)))
        #expect(change(.recurrence(.year)) == .setRecurrence(.interval(count: 1, unit: .year)))
        #expect(change(.due(.none)) == .setDue(nil))
        // The time of the day stays.
        let time = TaskTime(hour: 18, minute: 0)
        #expect(change(.due(.today)) == .setDue(TaskDue(date: today, time: time)))
        #expect(change(.due(.tomorrow)) == .setDue(TaskDue(date: today.adding(days: 1)!, time: time)))
        #expect(change(.due(.nextWeek)) == .setDue(TaskDue(date: today.adding(days: 7)!, time: time)))
    }

    @Test func everyPresetRoundTripsThroughTheMenu() throws {
        for recurrence in TaskRecurrence.presets {
            let item = try task("- [ ] a \(recurrence.token)")
            let shown = PreviewTaskMenuModel.details(of: item, today: today)
            #expect(shown.recurrence != .none && shown.customRecurrence == nil)
            let change = PreviewTaskMenuModel.change(.recurrence(shown.recurrence), of: item, today: today)
            #expect(change == .setRecurrence(recurrence))
        }
    }
}

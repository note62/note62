import Testing

@testable import TasksKit

@Suite struct TaskRecurrenceMenuTests {
    @Test func presetsAreDayWeekMonthYear() {
        #expect(TaskRecurrence.presets.map(\.token) == ["every day", "every week", "every month", "every year"])
        let allPresets = TaskRecurrence.presets.allSatisfy { $0.isPreset }
        #expect(allPresets)
    }

    @Test func otherRecurrencesAreNotPresets() {
        #expect(!TaskRecurrence.interval(count: 2, unit: .week).isPreset)
        #expect(!TaskRecurrence.weekdays([.mon, .thu]).isPreset)
    }

    /// Setting, changing and removing the repeat in a note keeps the rest of the line and the line endings.
    @Test func editingTheRepeatInANoteChangesOnlyThatToken() throws {
        let note = "# T\r\n- [ ] a @2026-12-11 !!\r\n- [ ] b every week #x ^id\r\n"
        let set = try #require(TaskItem.edit(in: note, line: 1) { $0.setRecurrence(.interval(count: 1, unit: .month)) })
        #expect(set == "# T\r\n- [ ] a @2026-12-11 !! every month\r\n- [ ] b every week #x ^id\r\n")
        let changed = try #require(
            TaskItem.edit(in: note, line: 2) { $0.setRecurrence(.interval(count: 1, unit: .day)) })
        #expect(changed == "# T\r\n- [ ] a @2026-12-11 !!\r\n- [ ] b every day #x ^id\r\n")
        let removed = try #require(TaskItem.edit(in: note, line: 2) { $0.setRecurrence(nil) })
        #expect(removed == "# T\r\n- [ ] a @2026-12-11 !!\r\n- [ ] b #x ^id\r\n")
    }

    @Test func settingTheSameRepeatChangesNothing() throws {
        let note = "- [ ] a every week\n"
        let same = try #require(TaskItem.edit(in: note, line: 0) { $0.setRecurrence(.interval(count: 1, unit: .week)) })
        #expect(same == note)
    }
}

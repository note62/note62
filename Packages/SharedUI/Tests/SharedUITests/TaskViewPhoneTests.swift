import EditorKit
import Foundation
import TasksKit
import Testing
import VaultKit

@testable import SharedUI

private func day(_ offset: Int) throws -> TaskDate {
    let today = try #require(TaskDate(Date(), in: .current))
    return try #require(today.adding(days: offset))
}

/// What the tab of tasks of the phone relies on: a view that belongs to no tab of the session, the swipe actions
/// and the texts shared with the Mac.
@MainActor
@Suite struct TaskViewPhoneTests {
    private func read(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func aViewOutsideTheTabsReadsTheIndexAndSwitchesViews() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n- [ ] two @\(try day(2))\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .today)
        await model.reload()
        #expect(model.sections.flatMap(\.rows).map(\.task.text) == ["one"])
        #expect(session.taskView == nil)
        model.select(.upcoming)
        await model.reload()
        #expect(model.sections.flatMap(\.rows).map(\.task.text) == ["two"])
        #expect(session.taskView == nil)
    }

    @Test func completingATaskWritesItIntoTheNote() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] one @\(try day(0))\n- [x] shut @\(try day(0))\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .today)
        await model.reload()
        let row = try #require(model.sections.flatMap(\.rows).first)
        model.complete(row)
        let completed = try read(folder, "A.md")
        #expect(completed.hasPrefix("- [x] one"))
        // A closed task is not touched by the swipe.
        var closed = row
        let shutToday = try day(0)
        closed.task = try #require(TaskItem.parse(line: "- [x] shut @\(shutToday)"))
        closed.line = 1
        model.complete(closed)
        let unchanged = try read(folder, "A.md")
        #expect(unchanged == completed)
        #expect(model.failure == nil)
    }

    @Test func completingARepeatingTaskLeavesItsNextOccurrence() async throws {
        let folder = try TempFolder()
        let today = try day(0)
        try folder.write("A.md", "- [ ] water @\(today) every week\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .today)
        await model.reload()
        let row = try #require(model.sections.flatMap(\.rows).first)
        model.complete(row)
        let text = try read(folder, "A.md")
        let next = try day(7)
        #expect(text.contains("- [x] water"))
        #expect(text.contains("- [ ] water @\(next) every week"))
        #expect(model.failure == nil)
    }

    @Test func postponingATaskWithoutADateGivesItTomorrow() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] someday\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .noDate)
        await model.reload()
        let row = try #require(model.sections.flatMap(\.rows).first)
        model.postponeToTomorrow(row)
        let tomorrow = try day(1)
        let text = try read(folder, "A.md")
        #expect(text == "- [ ] someday @\(tomorrow)\n")
    }

    @Test func postponingMovesTheTaskToTomorrowAndKeepsTheTime() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] late @\(try day(-3))\n- [ ] meeting @\(try day(0)) 09:30\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .today)
        await model.reload()
        let rows = model.sections.flatMap(\.rows)
        let late = try #require(rows.first { $0.task.text == "late" })
        let meeting = try #require(rows.first { $0.task.text == "meeting" })
        model.postponeToTomorrow(late)
        model.postponeToTomorrow(meeting)
        let tomorrow = try day(1)
        let text = try read(folder, "A.md")
        #expect(text == "- [ ] late @\(tomorrow)\n- [ ] meeting @\(tomorrow) 09:30\n")
        #expect(model.failure == nil)
    }

    /// The date picker of a row with its Repeat row writes the due date and the repeat in one edit; from "Custom…" a
    /// task without a due date gets one only when another day than today, or a time, was chosen.
    @Test func theDatePickerWritesTheDueDateAndTheRepeatTogether() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "- [ ] water every week\n- [ ] pay every month\n- [ ] call\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let model = TaskViewModel(session: session, kind: .noDate)
        await model.reload()
        let rows = model.sections.flatMap(\.rows)
        let water = try #require(rows.first { $0.task.text == "water" })
        let pay = try #require(rows.first { $0.task.text == "pay" })
        let call = try #require(rows.first { $0.task.text == "call" })
        let custom = try #require(TaskItem.parse(line: "- [ ] a every 2 weeks on mon,thu")?.recurrence)
        let today = try day(0)
        let later = try day(3)
        model.setSchedule(DatePickerValue(date: today, recurrence: custom), of: water, fromRepeatMenu: true)
        model.setSchedule(DatePickerValue(date: later, recurrence: custom), of: pay, fromRepeatMenu: true)
        model.setSchedule(DatePickerValue(date: today, recurrence: TaskRecurrence(.workdays)), of: call)
        let text = try read(folder, "A.md")
        #expect(
            text == "- [ ] water every 2 weeks on mon,thu\n- [ ] pay every 2 weeks on mon,thu @\(later)\n"
                + "- [ ] call @\(today) every weekday\n")
        #expect(model.failure == nil)
    }

    @Test func dueDatesReadAsTodayAndTomorrow() throws {
        let now = Date()
        let today = try day(0)
        let tomorrow = try day(1)
        let later = try day(3)
        let far = TaskDue(date: try day(400))
        let british = Locale(identifier: "en_GB")
        #expect(TaskDueText.text(TaskDue(date: today), now: now, locale: british) == "Today")
        #expect(
            TaskDueText.text(TaskDue(date: tomorrow, time: TaskTime(hour: 15, minute: 5)), now: now, locale: british)
                == "Tomorrow 15:05")
        #expect(!TaskDueText.text(far, now: now).isEmpty)
        #expect(TaskDates.day(TaskDates.date(later) ?? now) == later)
    }

    @Test func theTimeOfADueDateFollowsTheLocale() throws {
        // Noon UTC of 2026-12-10: the same day in every time zone the tests run in.
        let now = Date(timeIntervalSince1970: 1_796_904_000)
        let day = try #require(TaskDate(year: 2026, month: 12, day: 20))
        let due = TaskDue(date: day, time: TaskTime(hour: 15, minute: 5))
        let american = TaskDueText.text(due, now: now, locale: Locale(identifier: "en_US"))
            .replacingOccurrences(of: "\u{202F}", with: " ")
        #expect(american.hasPrefix("Dec 20") && american.hasSuffix("3:05 PM"))
        let british = TaskDueText.text(due, now: now, locale: Locale(identifier: "en_GB"))
        #expect(british.hasPrefix("20 Dec") && british.hasSuffix("15:05"))
        let czech = TaskDueText.text(due, now: now, locale: Locale(identifier: "cs_CZ"))
        #expect(czech.hasSuffix("15:05") && !czech.contains("2026"))
    }

    @Test func sectionsAreTitledByTheirGroup() throws {
        let overdue = TaskViewSection(kind: .overdue, rows: [])
        let today = TaskViewSection(kind: .today, rows: [])
        let all = TaskViewSection(kind: .all, rows: [])
        let date = try day(2)
        let dayGroup = TaskViewSection(kind: .day(date), rows: [])
        #expect(overdue.title(grouping: nil, dayText: { _ in "x" }) == "Overdue")
        #expect(today.title(grouping: nil, dayText: { _ in "x" }) == "Today")
        #expect(all.title(grouping: nil, dayText: { _ in "x" }).isEmpty)
        #expect(dayGroup.title(grouping: nil, dayText: { _ in "Friday" }) == "Friday")
        let area = TaskViewBucket(key: .area("Home"), hasFolder: false, parent: nil)
        #expect(
            TaskViewSection(kind: .all, rows: [], bucket: area).title(grouping: .area, dayText: { _ in "" })
                == "Home (no folder)")
        let none = TaskViewBucket(key: .unassigned, hasFolder: false, parent: nil)
        #expect(
            TaskViewSection(kind: .all, rows: [], bucket: none).title(grouping: .area, dayText: { _ in "" })
                == "No Area")
        #expect(
            TaskViewSection(kind: .all, rows: [], bucket: none).title(grouping: .project, dayText: { _ in "" })
                == "No Project")
    }

    @Test func everyFailureHasAText() {
        for failure in [TaskEditFailure.stale, .refused("x"), .unavailable] {
            #expect(!TaskEditFailureText.message(failure).isEmpty)
        }
    }
}

import Foundation
import Testing

@testable import TasksKit

private let prague = TimeZone(identifier: "Europe/Prague")!

private func at(_ text: String, in zone: TimeZone = prague) -> Date {
    let parts = text.split(whereSeparator: { "- :".contains($0) }).compactMap { Int($0) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(
        from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4]))!
}

private func badge(_ text: String, now: String, in zone: TimeZone = prague) -> Int {
    let entries = TaskItem.parseAll(in: text).map { TaskEntry(notePath: "A.md", task: $0) }
    return TaskDockBadge.count(of: entries, context: TaskViewContext(now: at(now, in: zone), timeZone: zone)!)
}

@Suite struct TaskDockBadgeTests {
    private let now = "2026-12-11 12:00"

    @Test func openAndInProgressTasksDueTodayOrEarlierAreCounted() {
        #expect(badge("- [ ] a @2026-12-11\n- [@] b @2026-12-10\n- [ ] c @2026-12-01\n", now: now) == 3)
    }

    @Test func doneCancelledAndPostponedTasksAreNot() {
        let text = "- [x] a @2026-12-11 done:2026-12-11\n- [-] b @2026-12-11\n- [~] c @2026-12-11\n"
        #expect(badge(text, now: now) == 0)
    }

    @Test func aTaskWithoutADueDateIsNot() {
        #expect(badge("- [ ] a\n- [@] b\n", now: now) == 0)
    }

    @Test func tomorrowIsNotCountedYesterdayIs() {
        #expect(badge("- [ ] a @2026-12-12\n", now: now) == 0)
        #expect(badge("- [ ] a @2026-12-10\n", now: now) == 1)
    }

    @Test func aTaskDueTodayAtALaterTimeIsCountedAlready() {
        #expect(badge("- [ ] a @2026-12-11 23:30\n", now: now) == 1)
    }

    @Test func theCountChangesAtMidnight() {
        let text = "- [ ] a @2026-12-12\n- [ ] b @2026-12-11\n"
        #expect(badge(text, now: "2026-12-11 23:59") == 1)
        #expect(badge(text, now: "2026-12-12 00:00") == 2)
    }

    @Test func theTimeZoneDecidesWhatTodayIs() {
        // 23:30 in Prague is already the next day in Auckland.
        let text = "- [ ] a @2026-12-12\n"
        #expect(badge(text, now: "2026-12-11 23:30") == 0)
        let auckland = TimeZone(identifier: "Pacific/Auckland")!
        let entries = TaskItem.parseAll(in: text).map { TaskEntry(notePath: "A.md", task: $0) }
        let context = TaskViewContext(now: at("2026-12-11 23:30"), timeZone: auckland)!
        #expect(TaskDockBadge.count(of: entries, context: context) == 1)
    }

    @Test func zeroMeansNoBadge() {
        #expect(TaskDockBadge.label(forCount: 0) == nil)
        #expect(TaskDockBadge.label(forCount: 12) == "12")
    }
}

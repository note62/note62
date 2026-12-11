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

private let note = """
    - [ ] evening @2026-12-11 20:00 #dům !!
    - [ ] morning @2026-12-11 08:00
    - [ ] all day @2026-12-11
    - [ ] yesterday @2026-12-10 23:59
    - [@] later today @2026-12-11 23:30
    - [x] finished @2026-12-11 07:00 done:2026-12-11
    """

private func entries(_ text: String = note) -> [TaskEntry] {
    TaskItem.parseAll(in: text).map { TaskEntry(notePath: "A.md", task: $0) }
}

private func evaluate(_ view: TaskView, now: String) -> [TaskGroup] {
    let context = TaskViewContext(now: at(now), timeZone: prague)!
    return TaskQuery(view: view).evaluate(entries(), context: context)
}

private func names(_ groups: [TaskGroup]) -> [String] { groups.flatMap(\.entries).map(\.task.text) }

@Suite struct OverdueWithTimeTests {
    @Test func aDueTimeThatHasComeIsOverdueAndNotToday() {
        let groups = evaluate(.today, now: "2026-12-11 21:00")
        #expect(groups.map(\.kind) == [.overdue, .today])
        #expect(groups[0].entries.map(\.task.text) == ["yesterday", "morning", "evening"])
        // A date without a time stays today for the whole day, and so does a time that has not come.
        #expect(groups[1].entries.map(\.task.text) == ["all day", "later today"])
    }

    @Test func theOverdueViewHasTheSameTasksAsTheOverdueGroup() {
        #expect(names(evaluate(.overdue, now: "2026-12-11 21:00")) == ["yesterday", "morning", "evening"])
    }

    @Test func theTaskIsTodayUntilItsMinuteComes() {
        #expect(evaluate(.today, now: "2026-12-11 19:59").map(\.kind) == [.overdue, .today])
        #expect(names(evaluate(.overdue, now: "2026-12-11 19:59")) == ["yesterday", "morning"])
        #expect(names(evaluate(.overdue, now: "2026-12-11 20:00")).contains("evening"))
    }

    @Test func aTaskDueAtMidnightIsOverdueFromTheFirstMinuteOfTheDay() {
        let early = entries("- [ ] early @2026-12-11 00:00\n")
        let context = TaskViewContext(now: at("2026-12-11 00:00"), timeZone: prague)!
        #expect(TaskQuery(view: .overdue).evaluate(early, context: context).count == 1)
    }

    @Test func aContextThatKnowsOnlyTheDayKeepsTodayWhole() {
        let context = TaskViewContext(today: TaskDate("2026-12-11")!)
        #expect(names(TaskQuery(view: .overdue).evaluate(entries(), context: context)) == ["yesterday"])
    }

    @Test func theTimeZoneDecidesWhatHasComeForATraveller() {
        // 20:00 in Prague is 14:00 in New York: the same instant is overdue at home and not yet on the road.
        let newYork = TimeZone(identifier: "America/New_York")!
        let call = entries("- [ ] call @2026-12-11 15:00\n")
        let now = at("2026-12-11 20:00")
        let home = TaskViewContext(now: now, timeZone: prague)!
        let away = TaskViewContext(now: now, timeZone: newYork)!
        #expect(TaskQuery(view: .overdue).evaluate(call, context: home).count == 1)
        #expect(TaskQuery(view: .overdue).evaluate(call, context: away).isEmpty)
    }

    @Test func theNextBoundaryIsTheNextDueTimeOfToday() throws {
        let now = at("2026-12-11 19:30")
        let context = try #require(TaskViewContext(now: now, timeZone: prague))
        let times = [TaskTime(hour: 23, minute: 30)!, TaskTime(hour: 20, minute: 0)!, TaskTime(hour: 8, minute: 0)!]
        #expect(context.nextBoundary(after: now, timeZone: prague, dueTimes: times) == at("2026-12-11 20:00"))
        // Nothing left today: the day changes.
        #expect(context.nextBoundary(after: now, timeZone: prague, dueTimes: [TaskTime]()) == at("2026-12-12 00:00"))
        let dayOnly = TaskViewContext(today: TaskDate("2026-12-11")!)
        #expect(dayOnly.nextBoundary(after: now, timeZone: prague, dueTimes: times) == nil)
    }
}

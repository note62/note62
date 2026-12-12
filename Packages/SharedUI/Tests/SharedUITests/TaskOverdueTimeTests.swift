import Foundation
import PreviewKit
import TasksKit
import Testing

@testable import SharedUI

/// A task due today at a time that has come is overdue, not "today": in the views, the counts and the preview.
@MainActor
@Suite(.serialized) struct TaskOverdueTimeTests {
    private let today = TaskDate(Date(), in: .current)!

    /// Today at `hour:minute` of the local calendar.
    private func localTime(_ hour: Int, _ minute: Int = 0) throws -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return try #require(
            calendar.date(
                from: DateComponents(
                    year: today.year, month: today.month, day: today.day, hour: hour, minute: minute)))
    }

    private func session() async throws -> (VaultSession, TempFolder) {
        let folder = try TempFolder()
        let yesterday = try #require(today.adding(days: -1))
        try folder.write(
            "A.md",
            """
            - [ ] evening @\(today) 20:00 #dům !!
            - [ ] night @\(today) 23:00
            - [ ] all day @\(today)
            - [ ] yesterday @\(yesterday)
            """)
        return (try await makeIndexedSession(folder), folder)
    }

    @Test func theViewListsATaskWhoseTimeHasComeAsOverdue() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let model = session.showTaskView(.today)
        await model.reload(now: try localTime(21))
        #expect(model.sections.map(\.kind) == [.overdue, .today])
        #expect(model.sections[0].rows.map(\.task.text) == ["yesterday", "evening"])
        #expect(model.sections[0].rows.allSatisfy { $0.isOverdue })
        #expect(model.sections[1].rows.map(\.task.text) == ["all day", "night"])
        #expect(model.sections[1].rows.allSatisfy { !$0.isOverdue })
        // The same view an hour earlier: the evening task is still today.
        await model.reload(now: try localTime(19))
        #expect(model.sections[1].rows.map(\.task.text) == ["all day", "evening", "night"])
        #expect(model.sections[1].rows.allSatisfy { !$0.isOverdue })
    }

    @Test(.timeLimit(.minutes(1)))
    func theCountsFollowTheTimeOfDay() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        session.refreshTaskCounts(now: try localTime(19))
        #expect(await waitUntil(watching: { _ = session.taskCounts }, until: { session.taskCounts.today == 3 }))
        #expect(session.taskCounts.today == 3 && session.taskCounts.overdue == 1)
        session.refreshTaskCounts(now: try localTime(21))
        #expect(await waitUntil(watching: { _ = session.taskCounts }, until: { session.taskCounts.overdue == 2 }))
        #expect(session.taskCounts.today == 2 && session.taskCounts.overdue == 2)
    }

    @Test func aTasksBlockOfThePreviewMarksTheOverdueOne() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let views = await session.taskBlockViews(in: "```tasks\nview: today\n```\n", now: try localTime(21))
        let view = try #require(views[PreviewTaskView.key(forBlock: "view: today")])
        #expect(view.items.map(\.text) == ["yesterday", "evening", "all day", "night"])
        #expect(view.items.map(\.isOverdue) == [true, true, false, false])
        #expect(view.items.map(\.group) == ["Overdue", "Overdue", "Today", "Today"])
    }

    @Test func theSessionWakesAtTheNextDueTimeOfTheDay() async throws {
        let (session, folder) = try await session()
        defer { session.stop(); withExtendedLifetime(folder) {} }
        let now = Date()
        let context = try #require(TaskViewContext(now: now, timeZone: .current))
        let later = try #require(TaskTime(hour: 23, minute: 59))
        session.scheduleOverdueBoundary(context: context, now: now, dueTimes: [later])
        #expect(session.overdueTimer != nil)
        // A clock that is not the real one (a test) sets no timer.
        session.scheduleOverdueBoundary(context: context, now: now.addingTimeInterval(-86400), dueTimes: [later])
        #expect(session.overdueTimer == nil)
    }
}

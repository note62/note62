import Foundation
import TasksKit
import Testing

@testable import SharedUI

@MainActor
// Serialized: `aDayChangeTellsTheViews` posts a notification that every live session receives, which would
// refresh the counts of the other tests with the real date.
@Suite(.serialized) struct TaskCountsTests {
    @Test func countsTheViewsOfTheSidebar() async throws {
        let folder = try TempFolder()
        let today = try #require(TaskDate(Date(), in: .current))
        let yesterday = try #require(today.adding(days: -1))
        let tomorrow = try #require(today.adding(days: 1))
        try folder.write(
            "Tasks.md",
            """
            - [ ] due today @\(today)
            - [ ] late @\(yesterday)
            - [@] working on it @\(tomorrow)
            - [ ] later @\(tomorrow)
            - [x] done @\(today)
            """)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        for _ in 0..<100 where session.taskCounts == TaskViewCounts() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(session.taskCounts == TaskViewCounts(today: 1, overdue: 1, inProgress: 1, upcoming: 2))
    }

    @Test func theCountsFollowTheDay() async throws {
        let folder = try TempFolder()
        let today = try #require(TaskDate(Date(), in: .current))
        let yesterday = try #require(today.adding(days: -1))
        let tomorrow = try #require(today.adding(days: 1))
        try folder.write(
            "Tasks.md",
            """
            - [ ] due today @\(today)
            - [ ] late @\(yesterday)
            - [ ] later @\(tomorrow)
            """)
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        for _ in 0..<100 where session.taskCounts == TaskViewCounts() { try await Task.sleep(for: .milliseconds(50)) }
        #expect(session.taskCounts == TaskViewCounts(today: 1, overdue: 1, inProgress: 0, upcoming: 1))
        // The next day nothing changed on disk, but "today" is another day: what was due today is overdue now.
        let nextDay = try #require(Calendar.current.date(byAdding: .day, value: 1, to: Date()))
        session.refreshTaskCounts(now: nextDay)
        for _ in 0..<100 where session.taskCounts.overdue < 2 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(session.taskCounts == TaskViewCounts(today: 1, overdue: 2, inProgress: 0, upcoming: 0))
    }

    @Test func aDayChangeTellsTheViews() async throws {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let before = session.dayRevision
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        for _ in 0..<100 where session.dayRevision == before { try await Task.sleep(for: .milliseconds(20)) }
        #expect(session.dayRevision == before + 1)
    }

    @Test func theSessionWatchesTheDayWhileItRuns() async throws {
        let folder = try TempFolder()
        let session = try await makeIndexedSession(folder)
        #expect(session.dayObservers.count == VaultSession.dayChangeNotifications.count)
        session.stop()
        #expect(session.dayObservers.isEmpty)
    }
}

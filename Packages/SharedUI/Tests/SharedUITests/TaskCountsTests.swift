import Foundation
import TasksKit
import Testing

@testable import SharedUI

@MainActor
@Suite struct TaskCountsTests {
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
}

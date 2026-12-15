import Foundation
import TasksKit
import Testing

@testable import SharedUI

/// Tasks of a folder with the role "Tasks only in notes" stay out of the sidebar numbers and the views, and a change
/// of the role shows without a restart (docs/07, "Lokální úkoly").
@MainActor
@Suite struct TaskOverviewLocalFolderTests {
    @Test func theRoleHidesTheTasksAndFollowsWithoutRestart() async throws {
        let folder = try TempFolder()
        let today = try #require(TaskDate(Date(), in: .current))
        try folder.write("Notes/live.md", "- [ ] live @\(today)\n")
        try folder.write("Reviews/Deep/week.md", "- [ ] week @\(today)\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts.today == 2 })
        #expect(!session.hasLocalTasks("Reviews"))

        try session.setLocalTasks("Reviews", enabled: true)
        #expect(session.hasLocalTasks("Reviews"))
        #expect(!session.hasLocalTasks("Reviews/Deep"))
        #expect(await eventually { session.taskCounts.today == 1 })
        let view = TaskViewModel(session: session, kind: .today)
        await view.reload()
        #expect(view.headerCount == 1)

        try session.setLocalTasks("Reviews", enabled: false)
        #expect(!session.hasLocalTasks("Reviews"))
        #expect(await eventually { session.taskCounts.today == 2 })
    }

    @Test func onlyAFolderOfTheTreeCanBeChanged() async throws {
        let folder = try TempFolder()
        try folder.write("Notes/live.md", "- [ ] live\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(session.canChangeLocalTasks("Notes"))
        #expect(!session.canChangeLocalTasks("Notes/live.md"))
        #expect(!session.canChangeLocalTasks(""))
        #expect(!session.canChangeLocalTasks("Missing"))
    }
}

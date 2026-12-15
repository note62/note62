import Foundation
import TasksKit
import Testing

@testable import SharedUI

/// Tasks of the archive stay out of the sidebar numbers, and a change of the role Archive shows without a restart
/// (docs/07, "Archiv a koš").
@MainActor
@Suite struct TaskOverviewArchiveTests {
    @Test func archiveTasksAreNotCountedAndTheRoleFollowsWithoutRestart() async throws {
        let folder = try TempFolder()
        let today = try #require(TaskDate(Date(), in: .current))
        try folder.write("Notes/live.md", "- [ ] live @\(today)\n")
        try folder.write("Archive/old.md", "- [ ] old @\(today)\n")
        try folder.write("Other/older.md", "- [ ] older @\(today)\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts.today == 3 })

        try session.vault.setFolderRole(.archive, to: "Archive")
        session.folderRolesDidChange()
        #expect(await eventually { session.taskCounts.today == 2 })
        let view = TaskViewModel(session: session, kind: .today)
        await view.reload()
        #expect(view.headerCount == 2)

        try session.vault.setFolderRole(.archive, to: "Other")
        session.folderRolesDidChange()
        #expect(await eventually { session.taskCounts.today == 2 })
        await view.reload()
        #expect(view.headerCount == 2)

        try session.vault.setFolderRole(.archive, to: nil)
        session.folderRolesDidChange()
        #expect(await eventually { session.taskCounts.today == 3 })
    }
}

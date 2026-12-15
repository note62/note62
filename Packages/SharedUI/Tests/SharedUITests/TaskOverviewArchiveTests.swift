import Foundation
import TasksKit
import Testing
import VaultKit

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

    /// Two windows of one vault share the index and the roles: the role Archive set in the earlier one shows in the
    /// overviews of both (the other one follows through its watch of the roles).
    @Test func theRoleChangedInTheEarlierWindowShowsInBothWindows() async throws {
        let folder = try TempFolder()
        let today = try #require(TaskDate(Date(), in: .current))
        try folder.write("Notes/live.md", "- [ ] live @\(today)\n")
        try folder.write("Archive/old.md", "- [ ] old @\(today)\n")
        let indexFolder = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        func open() async throws -> VaultSession {
            let session = VaultSession(
                vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
                indexLocation: .directory(indexFolder), dayNotifications: NotificationCenter())
            await session.start()
            await session.waitForIndex()
            return session
        }
        let earlier = try await open()
        let later = try await open()
        defer {
            earlier.stop()
            later.stop()
        }
        #expect(earlier.index === later.index)
        #expect(await eventually { earlier.taskCounts.today == 2 && later.taskCounts.today == 2 })
        later.startFolderRolesWatch(interval: .milliseconds(30))

        try earlier.vault.setFolderRole(.archive, to: "Archive")
        earlier.folderRolesDidChange()
        #expect(await eventually { earlier.taskCounts.today == 1 && later.taskCounts.today == 1 })
        let view = TaskViewModel(session: earlier, kind: .today)
        await view.reload()
        #expect(view.headerCount == 1)
    }
}

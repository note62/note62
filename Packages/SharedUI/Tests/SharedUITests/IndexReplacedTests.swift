import Foundation
import IndexKit
import TasksKit
import Testing

@testable import SharedUI

/// The database file of the index is deleted and created again while the session runs (issue 545).
@MainActor
@Suite struct IndexReplacedTests {
    private func removeDatabase(of index: VaultIndex) {
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: index.databaseURL.path + suffix)
        }
    }

    @Test func theSessionRecoversWhenTheDatabaseIsDeletedAndCreatedAgain() async throws {
        let folder = try TempFolder()
        try folder.write("Tasks.md", "- [ ] one\n- [ ] two\n- [@] three\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts.byArea == 3 && session.indexState == .ready })
        let old = try #require(session.index)
        let revision = session.indexRevision

        // Someone else deletes the file and an empty one appears in its place.
        removeDatabase(of: old)
        let vault = session.vault
        let replacement = try VaultIndex.open(vault: vault, directory: old.databaseURL.deletingLastPathComponent())
        #expect(old.isReplacedOnDisk)
        #expect(try await replacement.stats().notes == 0)

        session.refreshTaskCounts()
        #expect(await eventually { session.index != nil && session.index !== old && session.indexState == .ready })
        #expect(await eventually { session.indexRevision > revision && session.taskCounts.byArea == 3 })
        #expect(session.index?.isReplacedOnDisk == false)
        #expect(session.taskCountsFailure == nil)
        withExtendedLifetime(replacement) {}
    }

    @Test func aReplacedDatabaseIsNoticedByTheTaskView() async throws {
        let folder = try TempFolder()
        try folder.write("Tasks.md", "- [ ] one\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts.byArea == 1 })
        let old = try #require(session.index)
        let model = TaskViewModel(session: session, kind: .byArea)
        removeDatabase(of: old)
        await model.reload()
        #expect(await eventually { session.index !== old && session.indexState == .ready })
        #expect(await eventually { session.indexRevision > 0 && session.taskCounts.byArea == 1 })
    }

    @Test func aFailedReadOfTheCountsShowsInTheState() async throws {
        let folder = try TempFolder()
        try folder.write("Tasks.md", "- [ ] one\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts.byArea == 1 })
        try session.index?.close()

        session.refreshTaskCounts()
        #expect(await eventually { session.taskCountsFailure != nil })
        #expect(session.taskCounts.byArea == 1)  // the last numbers stay, the failure is not hidden behind them
    }

    @Test func aFailedReadOfAViewIsShownNotWaitedFor() async throws {
        let folder = try TempFolder()
        try folder.write("Tasks.md", "- [ ] one\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts.byArea == 1 })
        let model = TaskViewModel(session: session, kind: .byArea)
        try session.index?.close()

        await model.reload()
        #expect(model.loadFailure != nil)
        #expect(!model.isLoaded)
    }

    @Test func theRebuildFailureIsAStateWhenTheDatabaseCannotBeOpenedAgain() async throws {
        let folder = try TempFolder()
        try folder.write("Tasks.md", "- [ ] one\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        #expect(await eventually { session.taskCounts.byArea == 1 })
        let old = try #require(session.index)
        removeDatabase(of: old)
        // A folder in place of the file: the index cannot be opened again.
        try FileManager.default.createDirectory(at: old.databaseURL, withIntermediateDirectories: true)

        let model = TaskViewModel(session: session, kind: .byArea)
        session.refreshTaskCounts()
        #expect(
            await eventually {
                if case .failed = session.indexState { return true }
                return false
            })
        // The view shows the failure instead of a spinner (or the tasks of the old index).
        await model.reload()
        #expect(model.loadFailure != nil)

        // The folder is fixed: the button opens the index again.
        try FileManager.default.removeItem(at: old.databaseURL)
        await model.retry()
        #expect(model.loadFailure == nil)
        #expect(await eventually { session.indexState == .ready && session.index != nil })
        await model.reload()
        #expect(model.loadFailure == nil)
        #expect(model.isLoaded)
    }
}

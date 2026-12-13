import Foundation
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
final class MemoryTrashSweepStore: TrashSweepStore {
    var stored: [UUID: Date] = [:]
    func load(vault: UUID) -> Date? { stored[vault] }
    func save(_ date: Date, vault: UUID) { stored[vault] = date }
}

@MainActor
@Suite struct TrashTests {
    private static let day: TimeInterval = 86400

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("B.md", "# B\n")
        try folder.write("Work/C.md", "# C\n")
        try folder.write("Work/Deep/D.md", "# D\n")
        try folder.write("Journal/2026-12-01.md", "# day\n")
        return folder
    }

    private func session(
        _ folder: TempFolder, sweep: MemoryTrashSweepStore? = nil, start: Bool = true
    ) async throws -> VaultSession {
        let vault = try Vault.open(at: folder.url)
        let session = VaultSession(
            vault: vault, watcherBackend: .polling(interval: 0.1), autosaveDelay: .milliseconds(60),
            trashSweepStore: sweep, dayNotifications: NotificationCenter())
        if start { await session.start() }
        // The emptying that the opening starts is over before a test sets its own clock.
        await session.items.sweepTask?.value
        return session
    }

    // MARK: Emptying after the retention

    @Test func theTrashIsEmptiedAfterThirtyDaysAndNotBefore() async throws {
        let folder = try vaultFolder()
        let store = MemoryTrashSweepStore()
        let session = try await session(folder, sweep: store)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("B.md")
        let trashedAt = Date()
        session.now = { trashedAt.addingTimeInterval(29 * Self.day) }
        let early = await session.sweepTrashIfDue()
        #expect(early == 0)
        #expect(folder.exists(trashed.trashPath))
        // A day later the thirty days are over.
        session.now = { trashedAt.addingTimeInterval(31 * Self.day) }
        let late = await session.sweepTrashIfDue()
        #expect(late == 1)
        #expect(!folder.exists(trashed.trashPath))
    }

    @Test func theTrashIsEmptiedAtMostOnceADay() async throws {
        let folder = try vaultFolder()
        let store = MemoryTrashSweepStore()
        let session = try await session(folder, sweep: store)
        defer { session.stop() }
        let base = Date().addingTimeInterval(31 * Self.day)
        session.now = { base }
        let first = await session.sweepTrashIfDue()
        #expect(first == 0)
        #expect(store.stored[session.vault.id] == base)
        // Trashed a month before the clock of the session.
        let trashPath = try session.vault.moveToTrash("B.md", at: Date())
        let trashed = TrashedItem(
            path: "B.md", trashPath: trashPath, isFolder: false, name: "B", pinned: [], roles: [:])
        // The file is old enough, but eleven hours after the last emptying it is too soon to look.
        session.now = { base.addingTimeInterval(11 * 3600) }
        let tooSoon = await session.sweepTrashIfDue()
        #expect(tooSoon == nil)
        #expect(folder.exists(trashed.trashPath))
        // A day and an hour after the last emptying it runs again.
        session.now = { base.addingTimeInterval(25 * 3600) }
        let again = await session.sweepTrashIfDue()
        #expect(again == 1)
        #expect(!folder.exists(trashed.trashPath))
    }

    @Test func aClockSetBackDoesNotBlockTheEmptying() async throws {
        let folder = try vaultFolder()
        let store = MemoryTrashSweepStore()
        let session = try await session(folder, sweep: store)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("B.md")
        let moment = Date().addingTimeInterval(31 * Self.day)
        store.stored[session.vault.id] = moment.addingTimeInterval(10 * Self.day)  // in the future
        session.now = { moment }
        let removed = await session.sweepTrashIfDue()
        #expect(removed == 1)
        #expect(!folder.exists(trashed.trashPath))
    }

    @Test func openingTheVaultEmptiesTheTrashOffTheMainThread() async throws {
        let folder = try vaultFolder()
        // The file was trashed in an earlier run.
        let earlier = try Vault.open(at: folder.url)
        let trashPath = try earlier.moveToTrash("B.md")
        let store = MemoryTrashSweepStore()
        let session = try await session(folder, sweep: store, start: false)
        defer { session.stop() }
        session.now = { Date().addingTimeInterval(31 * Self.day) }
        await session.start()
        #expect(await eventually { !folder.exists(trashPath) })
        #expect(await eventually { store.stored[session.vault.id] != nil })
    }

    @Test func withoutAStoreTheSessionNeverEmptiesTheTrash() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("B.md")
        session.now = { Date().addingTimeInterval(400 * Self.day) }
        let removed = await session.sweepTrashIfDue()
        #expect(removed == nil)
        #expect(folder.exists(trashed.trashPath))
    }

    // MARK: Undo and the roles

    @Test func theUndoGivesTheRoleOfAFolderBack() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.journal, to: "Journal")
        _ = try await session.moveToTrash("Journal")
        #expect(session.vault.folderRoles[.journal] == nil)
        try await session.restoreLastTrashed()
        #expect(session.vault.folderRoles[.journal] == "Journal")
    }

    @Test func theUndoDoesNotTakeARoleFromANewFolder() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        try session.vault.setFolderRole(.journal, to: "Journal")
        _ = try await session.moveToTrash("Journal")
        try folder.write("Diary/a.md", "# a\n")
        try session.vault.setFolderRole(.journal, to: "Diary")
        try await session.restoreLastTrashed()
        #expect(session.vault.folderRoles[.journal] == "Diary")
        #expect(folder.exists("Journal/2026-12-01.md"))
    }

    // MARK: Browser

    @Test func theBrowserListsWhatIsInTheTrashWithDaysLeft() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        _ = try await session.moveToTrash("Work")
        _ = try await session.moveToTrash("B.md")
        let trashedAt = Date()
        // The notes of the folder are first seen when the trash is listed (the session does it after the move).
        _ = try session.vault.listTrash(now: trashedAt)
        session.now = { trashedAt.addingTimeInterval(10 * Self.day + 3600) }
        let model = session.makeTrashModel()
        await model.load()
        #expect(model.phase == .loaded)
        #expect(model.rows.map(\.name).sorted() == ["B", "C", "D"])
        let deep = try #require(model.rows.first { $0.name == "D" })
        #expect(deep.folder == "Work/Deep")
        #expect(deep.daysLeft == 20)
        #expect(!deep.isLocked)
    }

    @Test func aLinkInTheTrashCanBeDeletedButNotRestored() async throws {
        let folder = try vaultFolder()
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent(".trash"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: folder.url.appendingPathComponent(".trash/Link"), withDestinationURL: folder.url)
        let session = try await session(folder)
        defer { session.stop() }
        let model = session.makeTrashModel()
        await model.load()
        let row = try #require(model.rows.first)
        #expect(!row.canRestore)
        model.requestEmptyAll()
        let asked = try #require(model.confirmation)
        model.cancel()
        await model.confirm(asked)
        #expect(model.rows.isEmpty)
        // The link was removed, not followed.
        #expect(folder.exists("A.md"))
    }

    @Test func aLockedNoteIsListedByNameAndKeepsItsBytes() async throws {
        let folder = try vaultFolder()
        let bytes: [UInt8] = [0xde, 0xad, 0xbe, 0xef]
        try folder.writeBytes("Secret.md.n62lock", bytes)
        let vault = try Vault.open(at: folder.url)
        let trashPath = try vault.moveToTrash("Secret.md.n62lock")
        let session = try await session(folder)
        defer { session.stop() }
        let model = session.makeTrashModel()
        await model.load()
        let row = try #require(model.rows.first)
        #expect(row.isLocked)
        #expect(row.name == "Secret")
        #expect(row.item.size == 4)
        #expect(folder.exists(trashPath))
        let path = await model.restore(row)
        #expect(path == "Secret.md.n62lock")
        let back = try Data(contentsOf: folder.url.appendingPathComponent("Secret.md.n62lock"))
        #expect(back == Data(bytes))
    }

    @Test func restoringPutsTheNoteBackAndShowsItInTheTree() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        _ = try await session.moveToTrash("Work/C.md")
        // The bar of the undo is gone when the item is restored from the browser instead.
        #expect(session.lastTrashed != nil)
        let model = session.makeTrashModel()
        await model.load()
        let row = try #require(model.rows.first)
        let path = await model.restore(row)
        #expect(path == "Work/C.md")
        #expect(folder.exists("Work/C.md"))
        #expect(session.root.item(at: "Work/C.md") != nil)
        #expect(model.rows.isEmpty)
        #expect(session.lastTrashed == nil)
    }

    @Test func restoringNeverReplacesWhatTookThePlace() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        _ = try await session.moveToTrash("B.md")
        try folder.write("B.md", "# New B\n")
        let model = session.makeTrashModel()
        await model.load()
        let row = try #require(model.rows.first)
        let path = await model.restore(row)
        #expect(path == "B (obnoveno).md")
        let current = try String(contentsOf: folder.url.appendingPathComponent("B.md"), encoding: .utf8)
        let restored = try String(contentsOf: folder.url.appendingPathComponent("B (obnoveno).md"), encoding: .utf8)
        #expect(current == "# New B\n")
        #expect(restored == "# B\n")
    }

    @Test func deletingForGoodWaitsForTheConfirmation() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("B.md")
        let model = session.makeTrashModel()
        await model.load()
        let row = try #require(model.rows.first)
        model.requestDelete(row)
        #expect(model.confirmation == .delete(row))
        #expect(folder.exists(trashed.trashPath))
        model.cancel()
        #expect(folder.exists(trashed.trashPath))
        #expect(model.rows.count == 1)

        model.requestDelete(row)
        await model.confirm(.delete(row))
        #expect(!folder.exists(trashed.trashPath))
        #expect(model.rows.isEmpty)
        #expect(model.confirmation == nil)
    }

    @Test func theConfirmationThatTheDialogHandsOverIsDeletedEvenThoughTheDialogCancelledFirst() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("B.md")
        let model = session.makeTrashModel()
        await model.load()
        let row = try #require(model.rows.first)
        model.requestDelete(row)
        // What the views do: `presenting:` hands over the question, the dialog closes and cancels, and only then
        // the action of the button runs with the value it was given.
        let asked = try #require(model.confirmation)
        model.cancel()
        await model.confirm(asked)
        #expect(!folder.exists(trashed.trashPath))
        #expect(model.rows.isEmpty)
    }

    @Test func emptyingTheTrashDeletesWhatWasAskedAboutAndNotWhatCameLater() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        _ = try await session.moveToTrash("Work")
        let kept = try await session.moveToTrash("B.md")
        let model = session.makeTrashModel()
        await model.load()
        #expect(model.rows.count == 3)
        model.requestEmptyAll()
        guard case .emptyAll(let asked)? = model.confirmation else {
            Issue.record("the trash was not asked about")
            return
        }
        #expect(asked.count == 3)
        #expect(folder.exists(kept.trashPath))
        model.cancel()
        #expect(model.rows.count == 3)

        // The synchronization trashes one more file while the dialog is open.
        model.requestEmptyAll()
        let question = try #require(model.confirmation)
        model.cancel()
        try folder.write("Later.md", "later\n")
        _ = try session.vault.moveToTrash("Later.md", at: session.now())
        await model.confirm(question)
        let left = model.rows.map(\.name)
        #expect(left == ["Later"])
        #expect(!folder.exists(kept.trashPath))
        #expect(session.lastTrashed == nil)
        #expect(model.rows.count == 1)
    }

    @Test func theUndoBarGoesWhenTheBrowserTookSomethingOutOfTheTrashedFolder() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        _ = try await session.moveToTrash("Work")
        #expect(session.lastTrashed != nil)
        let model = session.makeTrashModel()
        await model.load()
        let row = try #require(model.rows.first)
        _ = await model.restore(row)
        // Undoing the whole folder would now find the folder in the way.
        #expect(session.lastTrashed == nil)
    }

    // MARK: Clock jump

    @Test func aClockThatJumpedFarForwardEmptiesNothingAndOnlyNotesTheTime() async throws {
        let folder = try vaultFolder()
        let store = MemoryTrashSweepStore()
        let session = try await session(folder, sweep: store)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("B.md")
        let last = Date()
        store.stored[session.vault.id] = last
        let jumped = last.addingTimeInterval(400 * Self.day)
        session.now = { jumped }
        let removed = await session.sweepTrashIfDue()
        #expect(removed == nil)
        #expect(folder.exists(trashed.trashPath))
        #expect(store.stored[session.vault.id] == jumped)
        // A day later the clock is believed.
        session.now = { jumped.addingTimeInterval(25 * 3600) }
        let next = await session.sweepTrashIfDue()
        #expect(next == 1)
        #expect(!folder.exists(trashed.trashPath))
    }

    @Test func aGapJustUnderTheLimitStillEmptiesTheTrash() async throws {
        let folder = try vaultFolder()
        let store = MemoryTrashSweepStore()
        let session = try await session(folder, sweep: store)
        defer { session.stop() }
        let trashed = try await session.moveToTrash("B.md")
        let last = Date()
        store.stored[session.vault.id] = last
        session.now = { last.addingTimeInterval(59 * Self.day) }
        let removed = await session.sweepTrashIfDue()
        #expect(removed == 1)
        #expect(!folder.exists(trashed.trashPath))
    }

    // MARK: Restoring into a protected folder

    private func protectedFolderSession() async throws -> (TempFolder, VaultSession) {
        let folder = try lockNotesFolder()
        try folder.write("Later/N.md", "# N\n\n\(secret)\n")
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return (folder, session)
    }

    @Test func theUndoLocksANoteThatCameBackIntoAFolderProtectedMeanwhile() async throws {
        let (folder, session) = try await protectedFolderSession()
        defer { session.stop() }
        _ = try await session.moveToTrash("Later/N.md")
        _ = try await session.lockFolder("Later")
        try await session.restoreLastTrashed()
        #expect(folder.exists("Later/N.md.n62lock"))
        #expect(!folder.exists("Later/N.md"))
        #expect(session.unprotectedMovedNotes.isEmpty)
    }

    @Test func theBrowserLocksANoteThatCameBackIntoAFolderProtectedMeanwhile() async throws {
        let (folder, session) = try await protectedFolderSession()
        defer { session.stop() }
        _ = try await session.moveToTrash("Later/N.md")
        _ = try await session.lockFolder("Later")
        let model = session.makeTrashModel()
        await model.load()
        let row = try #require(model.rows.first)
        let path = await model.restore(row)
        #expect(path == "Later/N.md")
        #expect(folder.exists("Later/N.md.n62lock"))
        #expect(!folder.exists("Later/N.md"))
    }

    @Test func aRestoreThatCannotLockSaysSo() async throws {
        let (folder, session) = try await protectedFolderSession()
        defer { session.stop() }
        _ = try await session.moveToTrash("Later/N.md")
        _ = try await session.lockFolder("Later")
        // The keys vanish: the note comes back as plain text, and the session says so.
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(".note62/locked.json"))
        try await session.restoreLastTrashed()
        #expect(folder.exists("Later/N.md"))
        #expect(session.unprotectedMovedNotes == ["Later/N.md"])
    }
}

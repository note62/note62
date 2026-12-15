import Foundation
import IndexKit
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The editor of a locked note keeps the records of the deferred rewrites that its version has: a save or a conflict
/// copy carries them, so a correct `[[B]]` is not taken for an original link to `folder/B.md` (docs/16, issue 231).
@MainActor
@Suite struct LockedNotesDeferredRewriteEditorTests {
    /// `A.md` and `folder/B.md` exist; the locked notes are given by name and text. The session is locked.
    private func lockedVault(
        _ folder: TempFolder, notes: [String: String], plain: [String: String] = [:]
    ) async throws -> VaultSession {
        try folder.write("A.md", "# A\n")
        for (name, text) in plain { try folder.write(name, text) }
        try folder.write("folder/B.md", "# B\n")
        for (name, text) in notes { try folder.write(name, text) }
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        for name in notes.keys { try await session.lockNote(name) }
        session.lockNotes()
        return session
    }

    private func renameAToB(_ session: VaultSession) async throws {
        let preview = try await session.planRefactor(.rename(path: "A.md", name: "B"))
        try await session.applyRefactor(preview)
    }

    private func plainText(_ session: VaultSession, _ folder: TempFolder, _ path: String) throws -> String {
        let unlocked = try #require(session.locks.currentSession)
        let plain = try unlocked.decrypt(try fileBytes(folder, path))
        return try #require(String(data: plain, encoding: .utf8))
    }

    /// A note whose file was deleted while its editor stayed open is written again by the next save; the records the
    /// editor's version had stay applied in it, though the old file is not there to be read.
    @Test func aDeletedNoteSavedAgainKeepsTheRecordsItHadApplied() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        let url = folder.url.appendingPathComponent("Secret.md.n62lock")
        let data = try Data(contentsOf: url)
        let access = VaultSession.lockedAccess(
            vault: session.vault, path: "Secret.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder, state: LockedFileState(data, plain: nil),
            carryProgress: session.rewriteProgressCarrier())
        try FileManager.default.removeItem(at: url)
        _ = try access.writer("See [[B]] and more.\n", "")

        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]] and more.\n", "not [[folder/B]]")
    }

    /// Two windows have the note open; one saves it twice (its stamps no longer name the version the other read), then
    /// the other closes with a conflict: the copy still has the records that version had.
    @Test func aConflictCopyKeepsTheRecordsAfterTheOtherWindowSavedTwice() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        let data = try Data(contentsOf: folder.url.appendingPathComponent("Secret.md.n62lock"))
        let (key, vault, holder) = (try session.locks.publicKey(), session.vault, session.locks.sessionHolder)
        let (carry, copier, lookup) = (
            session.rewriteProgressCarrier(), session.rewriteProgressCopier(), session.rewritesAppliedLookup()
        )
        var windows: [OpenNote.Access] = []
        for _ in 0..<2 {
            windows.append(
                VaultSession.lockedAccess(
                    vault: vault, path: "Secret.md.n62lock", key: key, sessions: holder,
                    state: LockedFileState(data, plain: nil), carryProgress: carry, markCopy: copier,
                    appliedRecords: lookup))
        }
        let (first, second) = (windows[0], windows[1])
        _ = try first.writer("See [[B]] once.\n", "")
        _ = try first.writer("See [[B]] twice.\n", "")
        let writeCopy = try #require(second.copy)
        try writeCopy("See [[B]].\n", "Secret (copy).md.n62lock")

        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret (copy).md.n62lock") == "See [[B]].\n", "not [[folder/B]]")
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]] twice.\n")
    }

    /// A note locked after the rename has an unchanged stamp for it: the editor still knows the note has the record,
    /// and its conflict copy keeps the link.
    @Test func aConflictCopyOfANoteLockedAfterTheRenameKeepsItsLinks() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(
            folder, notes: ["Secret.md": "See [[A]].\n"], plain: ["Later.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        try await session.lockNote("Later.md")
        if session.locks.currentSession == nil { try await session.locks.unlock(password: "pw") }
        let data = try Data(contentsOf: folder.url.appendingPathComponent("Later.md.n62lock"))
        let access = VaultSession.lockedAccess(
            vault: session.vault, path: "Later.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder, state: LockedFileState(data, plain: nil),
            markCopy: session.rewriteProgressCopier(), appliedRecords: session.rewritesAppliedLookup())
        let writeCopy = try #require(access.copy)
        try writeCopy("See [[B]].\n", "Later (copy).md.n62lock")

        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Later (copy).md.n62lock") == "See [[B]].\n", "not [[folder/B]]")
    }

    /// The editor was opened before the rename; the pass stamps its unchanged version afterwards. The record is
    /// added to what the editor remembers, so its save and then its conflict copy keep a link written after the rename.
    @Test func aRecordStampedAfterTheEditorOpenedIsKeptInItsCopy() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "Nothing.\n"])
        defer { session.stop() }
        try await session.locks.unlock(password: "pw")
        let data = try Data(contentsOf: folder.url.appendingPathComponent("Secret.md.n62lock"))
        let access = VaultSession.lockedAccess(
            vault: session.vault, path: "Secret.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder, state: LockedFileState(data, plain: nil),
            carryProgress: session.rewriteProgressCarrier(), markCopy: session.rewriteProgressCopier(),
            appliedRecords: session.rewritesAppliedLookup())
        try await renameAToB(session)
        #expect(await session.applyDeferredRewrites())
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })

        _ = try access.writer("See [[B]].\n", "")
        let writeCopy = try #require(access.copy)
        try writeCopy("See [[B]] here.\n", "Secret (copy).md.n62lock")
        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret (copy).md.n62lock") == "See [[B]] here.\n", "not [[folder/B]]")
    }

    /// One window saved the note twice and the file was deleted; the other window's save writes it again with the
    /// records its version had, though the journal no longer names that version.
    @Test func aNoteWrittenAgainFromAnOlderWindowKeepsItsRecords() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        let url = folder.url.appendingPathComponent("Secret.md.n62lock")
        let data = try Data(contentsOf: url)
        let (key, vault, holder) = (try session.locks.publicKey(), session.vault, session.locks.sessionHolder)
        let (carry, copier, lookup) = (
            session.rewriteProgressCarrier(), session.rewriteProgressCopier(), session.rewritesAppliedLookup()
        )
        var windows: [OpenNote.Access] = []
        for _ in 0..<2 {
            windows.append(
                VaultSession.lockedAccess(
                    vault: vault, path: "Secret.md.n62lock", key: key, sessions: holder,
                    state: LockedFileState(data, plain: nil), carryProgress: carry, markCopy: copier,
                    appliedRecords: lookup))
        }
        _ = try windows[0].writer("See [[B]] once.\n", "")
        _ = try windows[0].writer("See [[B]] twice.\n", "")
        try FileManager.default.removeItem(at: url)
        _ = try windows[1].writer("See [[B]] again.\n", "")

        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]] again.\n", "not [[folder/B]]")
    }

    /// A note locked after the rename, saved in the editor and opened again: its unchanged stamp still counts, so the
    /// conflict copy of the reopened editor keeps the link.
    @Test func aReopenedNoteLockedAfterTheRenameKeepsItsRecords() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(
            folder, notes: ["Secret.md": "See [[A]].\n"], plain: ["Later.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        try await session.lockNote("Later.md")
        if session.locks.currentSession == nil { try await session.locks.unlock(password: "pw") }
        let url = folder.url.appendingPathComponent("Later.md.n62lock")
        let (key, vault, holder) = (try session.locks.publicKey(), session.vault, session.locks.sessionHolder)
        let (carry, copier, lookup) = (
            session.rewriteProgressCarrier(), session.rewriteProgressCopier(), session.rewritesAppliedLookup()
        )
        let first = VaultSession.lockedAccess(
            vault: vault, path: "Later.md.n62lock", key: key, sessions: holder,
            state: LockedFileState(try Data(contentsOf: url), plain: nil), carryProgress: carry, markCopy: copier,
            appliedRecords: lookup)
        _ = try first.writer("See [[B]] edited.\n", "")
        // Opened again, from the file the save wrote.
        let reopened = VaultSession.lockedAccess(
            vault: vault, path: "Later.md.n62lock", key: key, sessions: holder,
            state: LockedFileState(try Data(contentsOf: url), plain: nil), carryProgress: carry, markCopy: copier,
            appliedRecords: lookup)
        let writeCopy = try #require(reopened.copy)
        try writeCopy("See [[B]].\n", "Later (copy).md.n62lock")

        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Later (copy).md.n62lock") == "See [[B]].\n", "not [[folder/B]]")
    }

    /// As above, but its folder is renamed after the save: the unchanged stamp is at the path the note had then, and
    /// the lookup follows the move backwards as the pass does.
    @Test func aReopenedNoteKeepsItsRecordsAfterItsFolderWasRenamed() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(
            folder, notes: ["Secret.md": "See [[A]].\n"], plain: ["notes/Later.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        try await session.lockNote("notes/Later.md")
        if session.locks.currentSession == nil { try await session.locks.unlock(password: "pw") }
        let (key, vault, holder) = (try session.locks.publicKey(), session.vault, session.locks.sessionHolder)
        let (carry, copier, lookup) = (
            session.rewriteProgressCarrier(), session.rewriteProgressCopier(), session.rewritesAppliedLookup()
        )
        let saved = VaultSession.lockedAccess(
            vault: vault, path: "notes/Later.md.n62lock", key: key, sessions: holder,
            state: LockedFileState(try fileBytes(folder, "notes/Later.md.n62lock"), plain: nil),
            carryProgress: carry, markCopy: copier, appliedRecords: lookup)
        _ = try saved.writer("See [[B]] edited.\n", "")
        let preview = try await session.planRefactor(.rename(path: "notes", name: "diary"))
        try await session.applyRefactor(preview)
        #expect(folder.exists("diary/Later.md.n62lock"))
        // Opened again at its new path, from the file the save wrote.
        let reopened = VaultSession.lockedAccess(
            vault: vault, path: "diary/Later.md.n62lock", key: key, sessions: holder,
            state: LockedFileState(try fileBytes(folder, "diary/Later.md.n62lock"), plain: nil),
            carryProgress: carry, markCopy: copier, appliedRecords: lookup)
        let writeCopy = try #require(reopened.copy)
        try writeCopy("See [[B]].\n", "diary/Later (copy).md.n62lock")

        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "diary/Later (copy).md.n62lock") == "See [[B]].\n", "not [[folder/B]]")
    }
}

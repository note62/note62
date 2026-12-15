import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A rename or a move cannot rewrite the links in locked notes (their text is never decrypted for it): the moves are
/// kept in the lock journal and replayed when the notes are unlocked (docs/16, issue 231).
@MainActor
@Suite struct LockedNotesDeferredRewriteTests {
    private let linking = "# Secret\n\nSee [[Garden]], [[Garden#Plan|plan]] and [x](Garden.md). Also [[Inbox]].\n"

    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Secret.md", linking)
        try folder.write("Garden.md", "# Garden\n\n## Plan\n\nBack to [[Inbox]].\n")
        try folder.write("Inbox.md", "# Inbox\n\nSee [[Garden]].\n")
        return folder
    }

    /// A vault with `Secret.md` locked; the session is locked when this returns.
    private func lockedVault(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        session.lockNotes()
        #expect(session.locks.state == .locked)
        return session
    }

    private func rename(_ session: VaultSession, _ path: String, to name: String) async throws {
        let preview = try await session.planRefactor(.rename(path: path, name: name))
        try await session.applyRefactor(preview)
    }

    private func plainText(_ session: VaultSession, _ folder: TempFolder, _ path: String) throws -> String {
        let unlocked = try #require(session.locks.currentSession)
        let plain = try unlocked.decrypt(try fileBytes(folder, path))
        return try #require(String(data: plain, encoding: .utf8))
    }

    private func rewriteRecords(_ session: VaultSession) -> [LockJournalRecord] {
        session.lockJournal.records().filter { $0.kind == .rewrite }
    }

    @Test func aRenameWhileLockedKeepsTheMoveAndNeverTouchesTheLockedNote() async throws {
        let folder = try vaultFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        let before = try fileBytes(folder, "Secret.md.n62lock")

        try await rename(session, "Garden.md", to: "Orchard")

        #expect(try fileBytes(folder, "Secret.md.n62lock") == before, "locked text is not decrypted for a rename")
        let records = rewriteRecords(session)
        #expect(records.count == 1)
        #expect(records.first?.rewrites == [.init(from: "Garden.md", to: "Orchard.md")])
        #expect(records.first?.device == session.lockDeviceID)
        // Plain notes were rewritten by the rename itself.
        #expect(try String(contentsOf: folder.url.appendingPathComponent("Inbox.md")).contains("[[Orchard]]"))
    }

    @Test func unlockingReplaysThePendingRenameOnTheLockedNote() async throws {
        let folder = try vaultFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await rename(session, "Garden.md", to: "Orchard")

        try await session.locks.unlock(password: "pw")
        #expect(
            await eventually {
                (try? self.plainText(session, folder, "Secret.md.n62lock"))?.contains("[[Orchard]]") == true
            })
        #expect(
            try plainText(session, folder, "Secret.md.n62lock")
                == "# Secret\n\nSee [[Orchard]], [[Orchard#Plan|plan]] and [x](Orchard.md). Also [[Inbox]].\n")
        let bytes = try fileBytes(folder, "Secret.md.n62lock")
        #expect(!dataContains(bytes, "Orchard"), "still encrypted")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        #expect(session.deferredRewriteIssues.isEmpty)
    }

    @Test func replayingAgainChangesNothing() async throws {
        let folder = try vaultFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await rename(session, "Garden.md", to: "Orchard")
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        let done = try fileBytes(folder, "Secret.md.n62lock")

        // Forget the acknowledgement (a crash between the write and the acknowledgement): the replay must not
        // write the note again.
        try FileManager.default.removeItem(
            at: folder.url.appendingPathComponent(".note62/lock-journal/acks/\(session.lockDeviceID).json"))
        await session.applyDeferredRewrites()
        #expect(try fileBytes(folder, "Secret.md.n62lock") == done)
        #expect(session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1)
        #expect(try plainText(session, folder, "Secret.md.n62lock").contains("[[Orchard]]"))
    }

    @Test func aRenameWithTheNotesUnlockedFixesTheLockedNoteAtOnce() async throws {
        let folder = try vaultFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await session.locks.unlock(password: "pw")

        try await rename(session, "Garden.md", to: "Orchard")

        #expect(try plainText(session, folder, "Secret.md.n62lock").contains("[[Orchard]]"))
        #expect(session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1)
    }

    @Test func aRenameBackAndForthEndsWithTheOriginalLinks() async throws {
        let folder = try vaultFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await rename(session, "Garden.md", to: "Orchard")
        try await rename(session, "Orchard.md", to: "Garden")
        #expect(rewriteRecords(session).count == 2)

        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 2 })
        #expect(try plainText(session, folder, "Secret.md.n62lock") == linking)
    }

    @Test func aRenameOnAnotherDeviceIsReplayedAfterTheSynchronization() async throws {
        // The other device renamed the plain note, rewrote the plain notes and wrote the record; all that arrives
        // here as files, while this device has the locked note as it was.
        let folder = try vaultFolder()
        let session = try await lockedVault(folder)
        session.stop()
        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent("Garden.md"), to: folder.url.appendingPathComponent("Orchard.md"))
        let journal = LockJournalStorage(vaultRoot: folder.url)
        let record = try LockJournalRecord.rewrite(
            [.init(from: "Garden.md", to: "Orchard.md")], device: "other-device", time: journal.causalTime())
        try journal.append(record)

        let reopened = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { reopened.stop() }
        try await reopened.locks.unlock(password: "pw")
        #expect(
            await eventually {
                (try? self.plainText(reopened, folder, "Secret.md.n62lock"))?.contains("[[Orchard]]") == true
            })
        #expect(await eventually { reopened.lockJournal.acknowledged(by: reopened.lockDeviceID).contains(record.id) })
    }

    @Test func aVaultWithoutLockedNotesWritesNoRecord() async throws {
        let folder = try vaultFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        try await rename(session, "Garden.md", to: "Orchard")
        #expect(rewriteRecords(session).isEmpty)
    }

    @Test func aVaultWithKeysWritesARecordEvenWhenNoLockedNoteIsShown() async throws {
        // A locked note in a folder that cannot be listed is not in the tree; the record must still be kept.
        let folder = try vaultFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(session.lockedNoteCount == 0)
        try await rename(session, "Garden.md", to: "Orchard")
        #expect(rewriteRecords(session).first?.rewrites == [.init(from: "Garden.md", to: "Orchard.md")])
    }

    @Test func aFolderMoveIsKeptAsOneMove() async throws {
        let folder = try vaultFolder()
        try folder.write("Docs/Page.md", "# Page\n")
        try folder.write("Secret.md", "See [[Docs/Page]] and [p](Docs/Page.md).\n")
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await rename(session, "Docs", to: "Manuals")
        #expect(rewriteRecords(session).first?.rewrites == [.init(from: "Docs", to: "Manuals")])

        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        #expect(
            try plainText(session, folder, "Secret.md.n62lock")
                == "See [[Manuals/Page]] and [p](Manuals/Page.md).\n")
    }

    @Test func recordsStayWhenAFolderCannotBeListed() async throws {
        let folder = try vaultFolder()
        try folder.write("Hidden/Other.md", "# Other\n")
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await rename(session, "Garden.md", to: "Orchard")
        VaultSession.ScanIO.setUnreadable(["Hidden"], in: session.vault)
        defer { VaultSession.ScanIO.setUnreadable([], in: session.vault) }

        try await session.locks.unlock(password: "pw")
        await session.applyDeferredRewrites()
        #expect(session.lockJournal.acknowledged(by: session.lockDeviceID).isEmpty)
        #expect(try plainText(session, folder, "Secret.md.n62lock").contains("[[Garden]]"))

        VaultSession.ScanIO.setUnreadable([], in: session.vault)
        await session.applyDeferredRewrites()
        #expect(session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1)
        #expect(try plainText(session, folder, "Secret.md.n62lock").contains("[[Orchard]]"))
    }

    /// A folder whose unlock for good is refused because of the pending rewrites stays a locked folder: a new note
    /// in it is still created encrypted.
    @Test func aRefusedFolderUnlockKeepsTheFolderLocked() async throws {
        let folder = try vaultFolder()
        try folder.write("Hidden/Other.md", "# Other\n")
        try folder.write("Vault/Keep.md", "See [[Garden]].\n")
        let session = try await lockedVault(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Vault")
        try await rename(session, "Garden.md", to: "Orchard")
        VaultSession.ScanIO.setUnreadable(["Hidden"], in: session.vault)
        defer { VaultSession.ScanIO.setUnreadable([], in: session.vault) }
        try await session.locks.unlock(password: "pw")

        await #expect(throws: NoteLockFailure.linksNotUpdated) {
            try await session.unlockFolderPermanently("Vault")
        }
        #expect(session.lockedFolders.contains("Vault"))
        let path = await session.createNote(named: "New", in: "Vault", text: "x\n", opening: false)
        #expect(path == "Vault/New.md.n62lock")
    }

    /// A rewrite record that cannot be read is not taken for a journal without it: unlocking for good is refused.
    @Test func unlockingForGoodIsRefusedWhileARecordCannotBeRead() async throws {
        let folder = try vaultFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await rename(session, "Garden.md", to: "Orchard")
        let record = try #require(session.lockJournal.records().first { $0.kind == .rewrite })
        let file = folder.url.appendingPathComponent(".note62/lock-journal/" + LockJournalStorage.fileName(for: record))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        try await session.locks.unlock(password: "pw")

        await #expect(throws: NoteLockFailure.linksNotUpdated) {
            try await session.unlockNotePermanently("Secret.md.n62lock")
        }
        #expect(folder.exists("Secret.md.n62lock") && !folder.exists("Secret.md"))
    }

    @Test func unlockingForGoodIsRefusedWhileTheRewritesCannotBeApplied() async throws {
        let folder = try vaultFolder()
        try folder.write("Hidden/Other.md", "# Other\n")
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await rename(session, "Garden.md", to: "Orchard")
        VaultSession.ScanIO.setUnreadable(["Hidden"], in: session.vault)
        defer { VaultSession.ScanIO.setUnreadable([], in: session.vault) }
        try await session.locks.unlock(password: "pw")

        await #expect(throws: NoteLockFailure.linksNotUpdated) {
            try await session.unlockNotePermanently("Secret.md.n62lock")
        }
        #expect(folder.exists("Secret.md.n62lock") && !folder.exists("Secret.md"))
        #expect(LockText.message(NoteLockFailure.linksNotUpdated).contains("Nothing was changed"))

        // Once the vault can be read, the rewrites are applied and the unlock goes through with the links fixed.
        VaultSession.ScanIO.setUnreadable([], in: session.vault)
        _ = try await session.unlockNotePermanently("Secret.md.n62lock")
        #expect(try String(contentsOf: folder.url.appendingPathComponent("Secret.md")).contains("[[Orchard]]"))
    }

    @Test func aRenameWaitsWhileAPassReadsTheVault() async throws {
        let folder = try vaultFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await rename(session, "Garden.md", to: "Orchard")

        // A pass is reading the moves and the vault.
        await session.refactorGate.acquire()
        let renaming = Task { try await self.rename(session, "Orchard.md", to: "Grove") }
        try? await Task.sleep(for: .milliseconds(400))
        #expect(folder.exists("Orchard.md") && !folder.exists("Grove.md"), "no move while the pass reads")
        session.refactorGate.release()
        try await renaming.value
        #expect(folder.exists("Grove.md") && !folder.exists("Orchard.md"))
        #expect(rewriteRecords(session).count == 2)
    }

    @Test func aPassWaitsWhileARenameMovesFilesAndIsLaterTheChainIsReplayed() async throws {
        let folder = try vaultFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await rename(session, "Garden.md", to: "Orchard")

        // A rename is in the middle: its files moved, its record is not written yet.
        await session.refactorGate.acquire()
        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent("Orchard.md"), to: folder.url.appendingPathComponent("Grove.md"))
        try await session.locks.unlock(password: "pw")  // starts a pass
        try? await Task.sleep(for: .milliseconds(400))
        #expect(session.lockJournal.acknowledged(by: session.lockDeviceID).isEmpty, "the pass waits")
        #expect(try plainText(session, folder, "Secret.md.n62lock").contains("[[Garden]]"))

        _ = session.recordDeferredRewrites([(from: "Orchard.md", to: "Grove.md")])
        session.refactorGate.release()
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 2 })
        #expect(try plainText(session, folder, "Secret.md.n62lock").contains("[[Grove]]"))
        #expect(!(try plainText(session, folder, "Secret.md.n62lock")).contains("[[Garden]]"))
    }

    @Test func unlockingForGoodWaitsForTheRewritesThatRun() async throws {
        let folder = try vaultFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await rename(session, "Garden.md", to: "Orchard")
        try await session.locks.unlock(password: "pw")
        await session.applyDeferredRewrites()

        // A pass that is still running.
        let (stream, release) = AsyncStream<Void>.makeStream()
        session.deferredRewriteTask = Task { for await _ in stream { break } }
        let unlocking = Task { try await session.unlockNotePermanently("Secret.md.n62lock") }
        try? await Task.sleep(for: .milliseconds(300))
        #expect(folder.exists("Secret.md.n62lock") && !folder.exists("Secret.md"))
        release.yield()
        _ = try await unlocking.value
        #expect(folder.exists("Secret.md") && !folder.exists("Secret.md.n62lock"))
    }
}

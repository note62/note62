import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Two overlaps that could leave a deferred rewrite that no pass applies (docs/16, issue 231): the stamps of a note
/// that was not locked, and a rename during the permanent unlocking.
@MainActor
@Suite struct LockedNotesDeferredRewriteGateTests {
    private func lockedVault(_ folder: TempFolder) async throws -> VaultSession {
        try folder.write("A.md", "# A\n")
        try folder.write("Secret.md", "See [[A]].\n")
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        session.lockNotes()
        return session
    }

    private func renameAToB(_ session: VaultSession) async throws {
        let preview = try await session.planRefactor(.rename(path: "A.md", name: "B"))
        try await session.applyRefactor(preview)
    }

    @Test func aPlainNoteThatCannotBeLockedDoesNotStampTheEncryptedNoteAtItsDestination() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await renameAToB(session)

        // The notes stay locked: no pass runs (it would stamp every locked note), only the locking stamps.
        try folder.write("Secret.md", "Another note.\n")  // a plain note next to the encrypted one
        await session.reload()
        #expect(session.root.item(at: "Secret.md")?.kind == .note, "the plain note is in the tree")
        await #expect(throws: Error.self) { try await session.lockNote("Secret.md") }
        #expect(folder.exists("Secret.md"), "the locking failed: its destination exists")

        // The stamps written for the file the locking would have created name that file only, not the older one.
        let hash = LockRewriteStamp.hash(of: try fileBytes(folder, "Secret.md.n62lock"))
        let stamps = session.lockJournal.rewriteProgress().values.flatMap { $0["Secret.md.n62lock"] ?? [] }
        #expect(!stamps.contains { $0.isApplied(toNoteWithHash: hash) }, "the encrypted note is not stamped")
    }

    @Test func aRenameWaitsUntilThePermanentUnlockingHasConvertedTheNote() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await session.locks.unlock(password: "pw")
        await session.applyDeferredRewrites()

        var renaming: Task<Void, Error>?
        session.beforeUnlockConversion = {
            // The pending rewrites are checked and the note is still encrypted.
            renaming = Task { try await self.renameAToB(session) }
            try? await Task.sleep(for: .milliseconds(400))
            #expect(folder.exists("A.md") && !folder.exists("B.md"), "no move before the note is plain")
        }
        _ = try await session.unlockNotePermanently("Secret.md.n62lock")
        session.beforeUnlockConversion = nil
        // Its plan was made while Secret was encrypted, so it would leave Secret's link as it is: refused.
        await #expect(throws: RefactorError.planOutdated) { try await #require(renaming).value }
        #expect(folder.exists("A.md") && !folder.exists("B.md"))
        #expect(folder.exists("Secret.md") && !folder.exists("Secret.md.n62lock"))

        // Planned again, the rename has the note that is plain now.
        await session.reload()
        try await renameAToB(session)
        #expect(folder.exists("B.md") && !folder.exists("A.md"))
        let secret = try String(contentsOf: folder.url.appendingPathComponent("Secret.md"), encoding: .utf8)
        #expect(secret == "See [[B]].\n")
    }

    /// A plan made while the conversion runs (counted already, the note still encrypted) is refused afterwards too.
    @Test func aPlanMadeDuringTheConversionIsRefused() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await session.locks.unlock(password: "pw")
        await session.applyDeferredRewrites()

        var plan: RefactorPreview?
        session.duringUnlockConversion = {
            plan = try? await session.planRefactor(.rename(path: "A.md", name: "B"))
        }
        _ = try await session.unlockNotePermanently("Secret.md.n62lock")
        session.duringUnlockConversion = nil
        let outdated = try #require(plan)
        await #expect(throws: RefactorError.planOutdated) { try await session.applyRefactor(outdated) }
        #expect(folder.exists("A.md") && !folder.exists("B.md"))
    }

    /// Two windows of one vault share the gate: a rename in one cannot run inside the permanent unlocking (or a pass)
    /// of the other.
    @Test func theWindowsOfOneVaultShareTheGate() async throws {
        let folder = try TempFolder()
        let first = try await makeLockSession(folder, services: lockServices())
        defer { first.stop() }
        let second = try await makeLockSession(folder, services: lockServices())
        defer { second.stop() }
        #expect(first.refactorGate === second.refactorGate)
        let other = try TempFolder()
        let elsewhere = try await makeLockSession(other, services: lockServices())
        defer { elsewhere.stop() }
        #expect(first.refactorGate !== elsewhere.refactorGate)
    }

    /// The locking holds the gate until the new encrypted notes have their stamps, so no pass sees one without them.
    @Test func theLockingWaitsForAPassToEnd() async throws {
        let folder = try TempFolder()
        try folder.write("Plain.md", "See [[B]].\n")
        let session = try await lockedVault(folder)
        defer { session.stop() }

        await session.refactorGate.acquire()  // a pass that runs
        let locking = Task { try await session.lockNote("Plain.md") }
        try? await Task.sleep(for: .milliseconds(400))
        #expect(folder.exists("Plain.md") && !folder.exists("Plain.md.n62lock"), "nothing is encrypted during a pass")
        session.refactorGate.release()
        _ = try await locking.value
        #expect(folder.exists("Plain.md.n62lock"))
    }

    /// The undo of a rename leaves out a note that was encrypted then and is plain now: it is refused.
    @Test func theUndoIsRefusedAfterAPermanentUnlocking() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await session.locks.unlock(password: "pw")
        try await renameAToB(session)
        #expect(await session.applyDeferredRewrites())
        _ = try await session.unlockNotePermanently("Secret.md.n62lock")
        #expect(session.lastRefactor != nil)

        await #expect(throws: RefactorError.planOutdated) { try await session.undoLastRefactor() }
        #expect(folder.exists("B.md") && !folder.exists("A.md"))
        let secret = try String(contentsOf: folder.url.appendingPathComponent("Secret.md"), encoding: .utf8)
        #expect(secret == "See [[B]].\n")
    }

    /// A rename whose moves cannot be recorded for the locked notes is turned back: nothing changes.
    @Test func aRenameThatCannotBeRecordedIsTurnedBack() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        let journal = folder.url.appendingPathComponent(".note62/lock-journal")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: journal.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: journal.path) }

        await #expect(throws: RefactorError.journalUnavailable) { try await self.renameAToB(session) }
        #expect(folder.exists("A.md") && !folder.exists("B.md"))
        #expect(!session.lockJournal.records().contains { $0.kind == .rewrite })
    }

    /// A lock that was interrupted before the note was encrypted and is finished by the recovery stamps the note as
    /// including the existing records, as the regular lock does: its links are not moved again by the next replay.
    @Test func aLockFinishedByTheRecoveryKeepsTheLinksOfThePlainNote() async throws {
        let folder = try TempFolder()
        try folder.write("folder/B.md", "# Other B\n")
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await renameAToB(session)  // [[B]] is now ambiguous for the record: it was folder/B before the move
        try folder.write("Diary.md", "See [[B]].\n")  // written after the rename: it means the moved B
        await session.reload()
        let record = try LockJournalRecord.transition(
            .lock, items: [.init(from: "Diary.md", to: "Diary.md.n62lock")], device: session.lockDeviceID)
        try session.lockJournal.beginPending(record, existingTargets: [], covered: ["Diary.md": []])

        let key = try session.locks.publicKey()
        let result = VaultSession.recoverPending(
            vault: session.vault, journal: session.lockJournal, key: key, session: nil, device: session.lockDeviceID)
        #expect(result.changed)
        #expect(folder.exists("Diary.md.n62lock") && !folder.exists("Diary.md"))
        #expect(session.lockJournal.pending().isEmpty)

        try await session.locks.unlock(password: "pw")
        #expect(await session.applyDeferredRewrites())
        let unlocked = try #require(session.locks.currentSession)
        let plain = try unlocked.decrypt(try fileBytes(folder, "Diary.md.n62lock"))
        #expect(String(data: plain, encoding: .utf8) == "See [[B]].\n")
    }

    /// A Markdown file dropped into a locked folder after a rename is encrypted with the stamps of a new note: its
    /// links are written against the vault as it is now and are not moved again by the older records.
    @Test func aNoteImportedIntoALockedFolderAfterTheRenameKeepsItsLinks() async throws {
        let folder = try TempFolder()
        try folder.write("folder/B.md", "# Other B\n")
        try folder.write("Locked/Keep.md", "# Keep\n")
        let outside = try TempFolder()
        try outside.write("Dropped.md", "See [[B]].\n")
        let session = try await lockedVault(folder)
        defer { session.stop() }
        if session.locks.currentSession == nil { try await session.locks.unlock(password: "pw") }
        _ = try await session.lockFolder("Locked")
        session.lockNotes()
        try await renameAToB(session)

        let stored = session.importFiles([outside.url.appendingPathComponent("Dropped.md")], intoFolder: "Locked")
        #expect(stored.count == 1)
        #expect(folder.exists("Locked/Dropped.md.n62lock"))

        try await session.locks.unlock(password: "pw")
        #expect(await session.applyDeferredRewrites())
        let unlocked = try #require(session.locks.currentSession)
        let plain = try unlocked.decrypt(try fileBytes(folder, "Locked/Dropped.md.n62lock"))
        #expect(String(data: plain, encoding: .utf8) == "See [[B]].\n", "not [[folder/B]]")
    }

    /// The encrypted copy of a plain note that was locked elsewhere meanwhile has the text of a plain note: it is
    /// stamped as a new note and the older records are not replayed on it.
    @Test func theEncryptedCopyOfAPlainNoteKeepsItsLinks() async throws {
        let folder = try TempFolder()
        try folder.write("folder/B.md", "# Other B\n")
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await renameAToB(session)

        let write = try #require(session.lockedCopyWriter(included: session.rewriteInclusion()))
        try write("See [[B]].\n", "Diary (local copy).md.n62lock")

        try await session.locks.unlock(password: "pw")
        #expect(await session.applyDeferredRewrites())
        let unlocked = try #require(session.locks.currentSession)
        let plain = try unlocked.decrypt(try fileBytes(folder, "Diary (local copy).md.n62lock"))
        #expect(String(data: plain, encoding: .utf8) == "See [[B]].\n", "not [[folder/B]]")
    }

    /// A plain note kept open with changes while another device locked it and then renamed a note it links to: the
    /// editor's text does not have that rename, so its encrypted copy is not stamped with it and the rename is replayed.
    @Test func theEncryptedCopyOfAnOpenPlainNoteGetsTheRenamesItDoesNotHave() async throws {
        let folder = try TempFolder()
        try folder.write("Diary.md", "See [[A]].\n")
        let session = try await lockedVault(folder)
        defer { session.stop() }
        session.open("Diary.md")
        #expect(await eventually { session.openNote?.path == "Diary.md" })
        let opened = try #require(session.openNote)

        try FileManager.default.moveItem(
            at: folder.url.appendingPathComponent("A.md"), to: folder.url.appendingPathComponent("B.md"))
        let record = try LockJournalRecord.rewrite(
            [.init(from: "A.md", to: "B.md")], device: "other-device", time: session.lockJournal.causalTime())
        try session.lockJournal.append(record)

        let write = try #require(session.lockedCopyWriter(included: opened.includedRewrites))
        try write("See [[A]].\n", "Diary (local copy).md.n62lock")

        try await session.locks.unlock(password: "pw")
        #expect(await session.applyDeferredRewrites())
        let unlocked = try #require(session.locks.currentSession)
        let plain = try unlocked.decrypt(try fileBytes(folder, "Diary (local copy).md.n62lock"))
        #expect(String(data: plain, encoding: .utf8) == "See [[B]].\n")
    }
}

extension LockedNotesDeferredRewriteGateTests {
    /// The regular lock writes the stamps of a note before its encrypted file: a stop right after the lock (before
    /// anything else runs) leaves a note that already has them, so its correct `[[B]]` is kept.
    @Test func aNoteIsStampedBeforeItsEncryptedFileIsWritten() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await renameAToB(session)
        try folder.write("folder/B.md", "# B\n")
        try folder.write("Plain.md", "See [[B]].\n")
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        await session.reload()
        let job = VaultSession.LockJobInput(
            vault: session.vault, tree: session.root, paths: ["Plain.md"], plan: AttachmentProtectionPlan(),
            choice: .keepReadable, copyNames: [:], key: try session.locks.publicKey(),
            session: session.locks.currentSession, device: session.lockDeviceID, inclusion: session.rewriteInclusion())
        guard case .done(let outcomes, _) = VaultSession.runLock(job) else {
            Issue.record("the lock ran")
            return
        }
        #expect(outcomes.allSatisfy { (try? $0.1.get()) != nil }, "the note is locked")

        await session.reload()
        #expect(await session.applyDeferredRewrites())
        let unlocked = try #require(session.locks.currentSession)
        let plain = try unlocked.decrypt(try fileBytes(folder, "Plain.md.n62lock"))
        #expect(String(data: plain, encoding: .utf8) == "See [[B]].\n", "not [[folder/B]]")
    }

    /// A Markdown file pasted into the editor of a protected note after a rename is encrypted with the stamps of a
    /// new note, as an imported one: its correct `[[B]]` is not moved again by the older record.
    @Test func aNotePastedIntoAProtectedNoteAfterTheRenameKeepsItsLinks() async throws {
        let folder = try TempFolder()
        try folder.write("folder/B.md", "# Other B\n")
        let outside = try TempFolder()
        try outside.write("Pasted.md", "See [[B]].\n")
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await renameAToB(session)

        let stored = session.storeAttachments(
            [.file(outside.url.appendingPathComponent("Pasted.md"))], forNote: "Secret.md.n62lock")
        let path = try #require(stored.first) + "." + LockedFile.pathExtension
        #expect(folder.exists(path))

        try await session.locks.unlock(password: "pw")
        await session.reload()
        #expect(await session.applyDeferredRewrites())
        let unlocked = try #require(session.locks.currentSession)
        let plain = try unlocked.decrypt(try fileBytes(folder, path))
        #expect(String(data: plain, encoding: .utf8) == "See [[B]].\n", "not [[folder/B]]")
    }
}

extension LockedNotesDeferredRewriteGateTests {
    /// The acknowledgement of another device that cannot be read (damaged, half synchronized) may hold the stamps of
    /// a note: the pass does not take them for missing and does not replay the records on the note again.
    @Test func aPassDoesNotReplayWhatAnUnreadableAcknowledgementHolds() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder)
        defer { session.stop() }
        try await renameAToB(session)
        try folder.write("folder/B.md", "# Other B\n")
        try await session.locks.unlock(password: "pw")
        #expect(await session.applyDeferredRewrites())
        let unlocked = try #require(session.locks.currentSession)
        #expect(
            String(data: try unlocked.decrypt(try fileBytes(folder, "Secret.md.n62lock")), encoding: .utf8)
                == "See [[B]].\n")
        // The stamps are only in the acknowledgement of another device now, and it cannot be read.
        let own = folder.url.appendingPathComponent(LockJournalAcks.path(device: session.lockDeviceID))
        var ack = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: own)) as? [String: Any])
        ack["rewriteProgress"] = nil
        try JSONSerialization.data(withJSONObject: ack).write(to: own)
        try folder.write(LockJournalAcks.path(device: "phone"), "{\"version\":1,")
        await session.reload()

        #expect(await session.applyDeferredRewrites() == false)
        let plain = try unlocked.decrypt(try fileBytes(folder, "Secret.md.n62lock"))
        #expect(String(data: plain, encoding: .utf8) == "See [[B]].\n", "not [[folder/B]]")
    }
}

/// The encrypted copy of an edit that synchronization writes is not stamped across a local move: the move may have
/// rewritten the text before its record was written, so the stamps read before would miss it.
@Suite struct SyncCopyStampTests {
    @Test func aCopyIsNotStampedWhenAMoveRanSinceTheRecordsWereRead() throws {
        let folder = try TempFolder()
        let support = LiveSyncBackend.lockSupport(for: try Vault.open(at: folder.url))
        let token = support.rewriteToken()
        LocalMoves.begin()
        #expect(support.rewriteToken() == nil, "a move is running")
        LocalMoves.end()
        #expect(throws: (any Error).self) { try support.stampNewNote(Data("x".utf8), "Copy.md.n62lock", [], token) }
        #expect(throws: (any Error).self) { try support.stampNewNote(Data("x".utf8), "Copy.md.n62lock", [], nil) }
    }
}

import Foundation
import IndexKit
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The progress of the deferred rewrites is kept per locked note: a link `[[B]]` is either an original link to
/// `folder/B.md` or one that was fixed already (`A` became `B`), and only the progress tells which (docs/16, issue 231).
@MainActor
@Suite struct LockedNotesDeferredRewriteProgressTests {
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

    /// The acknowledgement without the records it has processed (a crash before it was written), progress kept.
    private func forgetAcknowledgement(_ session: VaultSession, _ folder: TempFolder) throws {
        let url = folder.url.appendingPathComponent(".note62/lock-journal/acks/\(session.lockDeviceID).json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["processed"] = [String]()
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(session.lockJournal.acknowledged(by: session.lockDeviceID).isEmpty)
    }

    @Test func anUnchangedLinkToAnotherNoteKeepsItsTargetWhenTheNewNameCollides() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[B]] and [x](folder/B.md).\n"])
        defer { session.stop() }
        try await renameAToB(session)

        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[folder/B]] and [x](folder/B.md).\n")
        #expect(session.deferredRewriteIssues.isEmpty)
    }

    @Test func aLinkThatWasFixedAlreadyIsNotChangedAgain() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]].\n")
        let done = try fileBytes(folder, "Secret.md.n62lock")

        try forgetAcknowledgement(session, folder)
        #expect(await session.applyDeferredRewrites())
        #expect(try fileBytes(folder, "Secret.md.n62lock") == done)
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]].\n")
    }

    @Test func aPassThatStoppedAfterTheFirstNoteIsFinishedLater() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(
            folder, notes: ["Fixed.md": "See [[A]].\n", "Original.md": "See [[B]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        let originalBytes = try fileBytes(folder, "Original.md.n62lock")
        let originalURL = folder.url.appendingPathComponent("Original.md.n62lock")
        try Data("not a locked note".utf8).write(to: originalURL)  // the pass cannot read it
        try await session.locks.unlock(password: "pw")

        #expect(await !session.applyDeferredRewrites(), "the record stays while a note cannot be read")
        #expect(session.lockJournal.acknowledged(by: session.lockDeviceID).isEmpty)
        #expect(try plainText(session, folder, "Fixed.md.n62lock") == "See [[B]].\n")

        try originalBytes.write(to: originalURL)
        #expect(await session.applyDeferredRewrites())
        // `Fixed.md` is not replayed a second time (its `[[B]]` is not mistaken for the link to `folder/B.md`).
        #expect(try plainText(session, folder, "Fixed.md.n62lock") == "See [[B]].\n")
        #expect(try plainText(session, folder, "Original.md.n62lock") == "See [[folder/B]].\n")
        #expect(session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1)
    }

    @Test func replayingAgainAfterAnInterruptedAcknowledgementChangesNothing() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(
            folder, notes: ["Fixed.md": "See [[A]].\n", "Original.md": "See [[B]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        let fixed = try fileBytes(folder, "Fixed.md.n62lock")
        let original = try fileBytes(folder, "Original.md.n62lock")

        try forgetAcknowledgement(session, folder)
        #expect(await session.applyDeferredRewrites())
        #expect(try fileBytes(folder, "Fixed.md.n62lock") == fixed)
        #expect(try fileBytes(folder, "Original.md.n62lock") == original)
        #expect(try plainText(session, folder, "Original.md.n62lock") == "See [[folder/B]].\n")
    }

    @Test func aNoteLockedAfterTheRenameIsNotReplayed() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(
            folder, notes: ["Secret.md": "Nothing.\n"], plain: ["Later.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        let later = try String(contentsOf: folder.url.appendingPathComponent("Later.md"), encoding: .utf8)
        #expect(later == "See [[B]].\n")

        try await session.lockNote("Later.md")  // the notes stay locked: no pass has run yet
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        #expect(try plainText(session, folder, "Later.md.n62lock") == "See [[B]].\n")
    }

    @Test func theProgressOfANoteFollowsItsFolderBeingRenamed() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(
            folder, notes: ["Old/Secret.md": "See [[A]].\n", "Bad.md": "Nothing.\n"])
        defer { session.stop() }
        try await renameAToB(session)
        let badBytes = try fileBytes(folder, "Bad.md.n62lock")
        let badURL = folder.url.appendingPathComponent("Bad.md.n62lock")
        try Data("not a locked note".utf8).write(to: badURL)
        try await session.locks.unlock(password: "pw")
        #expect(await !session.applyDeferredRewrites(), "Bad.md cannot be read: the pass is incomplete")
        #expect(try plainText(session, folder, "Old/Secret.md.n62lock") == "See [[B]].\n")

        let preview = try await session.planRefactor(.rename(path: "Old", name: "New"))
        try await session.applyRefactor(preview)
        try badBytes.write(to: badURL)
        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "New/Secret.md.n62lock") == "See [[B]].\n")
    }

    @Test func aFileThatIsNeitherTheOneReadNorTheOneWrittenGetsTheRecordReplayed() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        try forgetAcknowledgement(session, folder)

        // Another device saved its own version of the note, which does not have the link fixed.
        let key = try #require(session.locks.currentSession).encryptionKey
        try LockedFile.encrypt(Data("See [[A]] again.\n".utf8), to: key)
            .write(to: folder.url.appendingPathComponent("Secret.md.n62lock"))
        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]] again.\n")
        #expect(session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1)
    }

    @Test func aLaterRewriteDoesNotMakeAnEarlierAppliedRecordUnapplied() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(
            folder, notes: ["Secret.md": "See [[A]] [[X]].\n", "Bad.md": "Nothing.\n"], plain: ["X.md": "# X\n"])
        defer { session.stop() }
        try await renameAToB(session)
        let badBytes = try fileBytes(folder, "Bad.md.n62lock")
        let badURL = folder.url.appendingPathComponent("Bad.md.n62lock")
        try Data("not a locked note".utf8).write(to: badURL)  // keeps the pass incomplete
        try await session.locks.unlock(password: "pw")
        #expect(await !session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]] [[X]].\n")

        let preview = try await session.planRefactor(.rename(path: "X.md", name: "Y"))
        try await session.applyRefactor(preview)
        #expect(await !session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]] [[Y]].\n")

        try badBytes.write(to: badURL)
        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]] [[Y]].\n", "not [[folder/B]]")
        #expect(session.lockJournal.acknowledged(by: session.lockDeviceID).count == 2)
    }

    @Test func savingAnUnlockedNoteKeepsTheRecordsItHasApplied() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(
            folder, notes: ["Secret.md": "See [[A]].\n", "Bad.md": "Nothing.\n"])
        defer { session.stop() }
        try await renameAToB(session)
        let badBytes = try fileBytes(folder, "Bad.md.n62lock")
        let badURL = folder.url.appendingPathComponent("Bad.md.n62lock")
        try Data("not a locked note".utf8).write(to: badURL)
        try await session.locks.unlock(password: "pw")
        #expect(await !session.applyDeferredRewrites())

        // The user edits the note in the editor: its file is replaced by the save.
        let url = folder.url.appendingPathComponent("Secret.md.n62lock")
        let data = try Data(contentsOf: url)
        let access = VaultSession.lockedAccess(
            vault: session.vault, path: "Secret.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder, state: LockedFileState(data, plain: nil),
            carryProgress: session.rewriteProgressCarrier())
        _ = try access.writer("See [[B]] and more.\n", "")
        #expect(try Data(contentsOf: url) != data)

        try badBytes.write(to: badURL)
        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]] and more.\n")
    }

    @Test func anEditorSaveDuringAReplayIsNotOverwritten() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        let url = folder.url.appendingPathComponent("Secret.md.n62lock")
        let original = try Data(contentsOf: url)
        let edited = try LockedFile.encrypt(Data("Edited.\n".utf8), to: try session.locks.publicKey())

        // An editor save holds the note while the replay that unlocking starts reaches it.
        let save = Task.detached { () -> Bool in
            LockedNoteWrites.serialized {
                Thread.sleep(forTimeInterval: 1)
                let untouched = (try? Data(contentsOf: url)) == original
                try? edited.write(to: url, options: .atomic)
                return untouched
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        try await session.locks.unlock(password: "pw")
        #expect(await save.value, "the replay waits for the save")
        _ = await session.applyDeferredRewrites()
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "Edited.\n")
    }

    @Test func aConflictCopyKeepsTheRecordsItsVersionHadApplied() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n", "Bad.md": "Nothing.\n"])
        defer { session.stop() }
        try await renameAToB(session)
        let badBytes = try fileBytes(folder, "Bad.md.n62lock")
        let badURL = folder.url.appendingPathComponent("Bad.md.n62lock")
        try Data("not a locked note".utf8).write(to: badURL)
        try await session.locks.unlock(password: "pw")
        #expect(await !session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]].\n")

        // The editor closes Secret with a conflict: its version goes to an encrypted copy.
        let data = try Data(contentsOf: folder.url.appendingPathComponent("Secret.md.n62lock"))
        let access = VaultSession.lockedAccess(
            vault: session.vault, path: "Secret.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder, state: LockedFileState(data, plain: nil),
            markCopy: session.rewriteProgressCopier(), appliedRecords: session.rewritesAppliedLookup())
        let writeCopy = try #require(access.copy)
        try writeCopy("See [[B]].\n", "Secret (copy).md.n62lock")

        try badBytes.write(to: badURL)
        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Secret (copy).md.n62lock") == "See [[B]].\n")
    }

    @Test func aLockedNoteCreatedAfterTheRenameIsNotReplayed() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        try folder.write("folder/B.md", "# B\n")
        try folder.write("Secret.md", "See [[A]].\n")
        try folder.write("Locked/Keep.md", "# Keep\n")
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        _ = try await session.lockFolder("Locked")
        session.lockNotes()
        try await renameAToB(session)

        // Written against the vault after the rename: its [[B]] is the new root B.md.
        let path = await session.createNote(named: "Later", in: "Locked", text: "See [[B]].\n", opening: false)
        #expect(path == "Locked/Later.md.n62lock")

        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        #expect(try plainText(session, folder, "Locked/Later.md.n62lock") == "See [[B]].\n")
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]].\n")
    }

    /// An encrypted note that this device gets only after it acknowledged the rename (a device that was offline
    /// wrote it before the rename) has no stamp, so the rename is replayed on it.
    @Test func aLockedNoteThatArrivesAfterTheAcknowledgementIsRewritten() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })

        let arrived = try LockedFile.encrypt(Data("Also [[A]].\n".utf8), to: try session.locks.publicKey())
        try arrived.write(to: folder.url.appendingPathComponent("Arrived.md.n62lock"))
        #expect(await session.applyDeferredRewrites())
        #expect(try plainText(session, folder, "Arrived.md.n62lock") == "Also [[B]].\n")
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]].\n")
    }

    /// A locked note created while a pass runs (after it read the progress) keeps its links: its stamps are written
    /// before the file, and the pass reads them again before it takes the links for original ones.
    @Test func aNoteCreatedDuringAPassKeepsItsLinks() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        let unlocked = try #require(session.locks.currentSession)
        let records = session.lockJournal.records().filter { $0.kind == .rewrite }
        let progressBefore = session.lockJournal.rewriteProgress()

        let later = try LockedFile.encrypt(Data("See [[B]].\n".utf8), to: try session.locks.publicKey())
        try #require(session.rewriteInclusion()).stamp(later, at: "Later.md.n62lock")
        try later.write(to: folder.url.appendingPathComponent("Later.md.n62lock"))
        let job = DeferredRewriteJob(
            vault: session.vault, aliases: [:],
            steps: records.map { $0.rewrites.map { DeferredLinkRewriter.Move(from: $0.from, to: $0.to) } },
            stepIDs: records.map(\.id), progress: progressBefore, journal: session.lockJournal,
            device: session.lockDeviceID, session: unlocked, key: unlocked.encryptionKey)
        let outcome = VaultSession.replayRewrites(job)
        #expect(!outcome.incomplete)
        #expect(try plainText(session, folder, "Later.md.n62lock") == "See [[B]].\n")
    }

    /// A locked note that arrives after an acknowledged record, while a later record is pending, gets both moves.
    @Test func aLateNoteGetsTheAcknowledgedRecordsBeforeThePendingOnes() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        session.lockNotes()
        let plan = try await session.planRefactor(.rename(path: "B.md", name: "C"))
        try await session.applyRefactor(plan)

        let arrived = try LockedFile.encrypt(Data("Also [[A]].\n".utf8), to: try session.locks.publicKey())
        try arrived.write(to: folder.url.appendingPathComponent("Arrived.md.n62lock"))
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 2 })
        #expect(try plainText(session, folder, "Arrived.md.n62lock") == "Also [[C]].\n")
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[C]].\n")
    }

    /// The stamp a new encrypted note gets before it is created holds only for its own file: when the creation fails
    /// because another file took the path, that file still gets the records.
    @Test func theStampOfANewNoteDoesNotHoldForAnotherFileAtItsPath() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        let key = try session.locks.publicKey()
        let ours = try LockedFile.encrypt(Data("See [[B]].\n".utf8), to: key)
        try #require(session.rewriteInclusion()).stamp(ours, at: "Other.md.n62lock")
        // An older note from another device takes the path first.
        let theirs = try LockedFile.encrypt(Data("See [[A]].\n".utf8), to: key)
        try theirs.write(to: folder.url.appendingPathComponent("Other.md.n62lock"))

        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        #expect(try plainText(session, folder, "Other.md.n62lock") == "See [[B]].\n")
    }

    /// A new encrypted note whose stamps cannot be written is not created: without them its links would be taken for
    /// original ones and rewritten by the older records.
    @Test func aLockedNoteIsNotCreatedWithoutItsStamps() async throws {
        let folder = try TempFolder()
        try folder.write("Locked/Keep.md", "# Keep\n")
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        _ = try await session.lockFolder("Locked")
        try await renameAToB(session)
        let acks = folder.url.appendingPathComponent(".note62/lock-journal/acks")
        try FileManager.default.createDirectory(at: acks, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: acks.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: acks.path) }

        let path = await session.createNote(named: "Later", in: "Locked", text: "See [[B]].\n", opening: false)
        #expect(path == nil)
        #expect(!folder.exists("Locked/Later.md.n62lock") && !folder.exists("Locked/Later.md"))
    }

    /// A new encrypted note is not created while a rewrite record cannot be read: it would get no stamp for it.
    @Test func aLockedNoteIsNotCreatedWhileARecordCannotBeRead() async throws {
        let folder = try TempFolder()
        try folder.write("Locked/Keep.md", "# Keep\n")
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        _ = try await session.lockFolder("Locked")
        try await renameAToB(session)
        let record = try #require(session.lockJournal.records().first { $0.kind == .rewrite })
        let file = folder.url.appendingPathComponent(".note62/lock-journal/" + LockJournalStorage.fileName(for: record))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }

        let path = await session.createNote(named: "Later", in: "Locked", text: "See [[B]].\n", opening: false)
        #expect(path == nil)
        #expect(!folder.exists("Locked/Later.md.n62lock") && !folder.exists("Locked/Later.md"))
    }

    /// A plain note is not locked while its stamps cannot be written: its links would be taken for original ones.
    @Test func aNoteIsNotLockedWithoutItsStamps() async throws {
        let folder = try TempFolder()
        try folder.write("Later.md", "See [[B]].\n")
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        let acks = folder.url.appendingPathComponent(".note62/lock-journal/acks")
        try FileManager.default.createDirectory(at: acks, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: acks.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: acks.path) }

        await #expect(throws: Error.self) { try await session.lockNote("Later.md") }
        #expect(folder.exists("Later.md") && !folder.exists("Later.md.n62lock"))
    }

    /// An editor save whose stamps cannot be carried over is refused: the next pass would replay the records on the
    /// saved text and could redirect a link that was updated already.
    @Test func anEditorSaveWithoutItsStampsIsRefused() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        let acks = folder.url.appendingPathComponent(".note62/lock-journal/acks")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: acks.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: acks.path) }

        let url = folder.url.appendingPathComponent("Secret.md.n62lock")
        let data = try Data(contentsOf: url)
        let access = VaultSession.lockedAccess(
            vault: session.vault, path: "Secret.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder, state: LockedFileState(data, plain: nil),
            carryProgress: session.rewriteProgressCarrier())
        #expect(throws: Error.self) { _ = try access.writer("See [[B]] and more.\n", "") }
        #expect(try Data(contentsOf: url) == data, "the note is not replaced")
    }
}

extension LockedNotesDeferredRewriteProgressTests {
    /// A note the records did not change is saved in the editor while the pass goes on with other notes: the save
    /// carries the stamp to its version, so the link the user wrote after the rename is not taken for an original one.
    @Test func aSaveRightAfterANoteWasLookedAtKeepsItsStamp() async throws {
        let folder = try TempFolder()
        let session = try await lockedVault(folder, notes: ["Secret.md": "Nothing.\n", "Other.md": "See [[A]].\n"])
        defer { session.stop() }
        try await renameAToB(session)
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.lockJournal.acknowledged(by: session.lockDeviceID).count == 1 })
        let unlocked = try #require(session.locks.currentSession)
        let records = session.lockJournal.records().filter { $0.kind == .rewrite }
        // The pass runs again from the start (the progress is forgotten, as before the first one).
        let ackURL = folder.url.appendingPathComponent(".note62/lock-journal/acks/\(session.lockDeviceID).json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: ackURL)) as? [String: Any])
        object["rewriteProgress"] = nil
        try JSONSerialization.data(withJSONObject: object).write(to: ackURL)

        let url = folder.url.appendingPathComponent("Secret.md.n62lock")
        let access = VaultSession.lockedAccess(
            vault: session.vault, path: "Secret.md.n62lock", key: try session.locks.publicKey(),
            sessions: session.locks.sessionHolder, state: LockedFileState(try Data(contentsOf: url), plain: nil),
            carryProgress: session.rewriteProgressCarrier())
        var job = DeferredRewriteJob(
            vault: session.vault, aliases: [:],
            steps: records.map { $0.rewrites.map { DeferredLinkRewriter.Move(from: $0.from, to: $0.to) } },
            stepIDs: records.map(\.id), progress: [:], journal: session.lockJournal,
            device: session.lockDeviceID, session: unlocked, key: unlocked.encryptionKey)
        job.afterNote = { path in
            if path == "Secret.md.n62lock" { _ = try? access.writer("See [[B]].\n", "") }
        }
        _ = VaultSession.replayRewrites(job)
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]].\n", "the save was written")

        job.afterNote = nil
        job.progress = session.lockJournal.rewriteProgress()
        _ = VaultSession.replayRewrites(job)
        #expect(try plainText(session, folder, "Secret.md.n62lock") == "See [[B]].\n")
    }
}

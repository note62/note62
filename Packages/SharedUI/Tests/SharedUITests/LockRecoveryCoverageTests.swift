import Foundation
import LockKit
import Testing

@testable import SharedUI
@testable import VaultKit

/// The recovery of an interrupted transition runs the checks of the regular one over the vault as it is now.
@MainActor
@Suite struct LockRecoveryCoverageTests {
    private let secretNote = "Secret.md"
    private let pic = "attachments/pic.png"

    private func vault() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write(secretNote, "# Secret\n\n\(secret)\n\n![[pic.png]]\n")
        try folder.writeBytes(pic, imageBytes("a"))
        try folder.writeBytes("attachments/new.png", imageBytes("b"))
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return (folder, session)
    }

    /// The mark a crash leaves: the attachment is encrypted (or not), the note is still plain.
    private func crashedLock(
        _ folder: TempFolder, _ session: VaultSession, planned: [String: [String]]?
    ) throws -> LockJournalStorage {
        let journal = session.lockJournal
        let record = try LockJournalRecord.transition(
            .lock,
            items: [
                .init(from: pic, to: pic + ".n62lock", isAttachment: true),
                .init(from: secretNote, to: secretNote + ".n62lock"),
            ], device: "mac-test")
        try journal.beginPending(record, covered: planned)
        return journal
    }

    private func addLink(_ folder: TempFolder) throws {
        try folder.write(secretNote, "# Secret\n\n\(secret)\n\n![[pic.png]]\n\n![[new.png]]\n")
    }

    @Test func aNoteThatGotALinkAfterTheCrashIsNotEncryptedAndTheFailureIsReported() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        let journal = try crashedLock(folder, session, planned: [secretNote: [pic]])
        try addLink(folder)
        await session.recoverLockTransitions()
        #expect(!folder.exists(secretNote + ".n62lock"), "the note is not locked on the old plan")
        #expect(folder.exists("attachments/new.png"), "the new attachment stays as it is")
        #expect(dataContains(try fileBytes(folder, secretNote), "new.png"))
        #expect(journal.pending().isEmpty)
        #expect(journal.records().contains { $0.kind == .cancel }, "the other devices keep their readable copy")
        #expect(session.attachmentFailure != nil)
    }

    @Test func theRecoveryWaitsForASaveThatBeganBeforeIt() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        _ = try crashedLock(folder, session, planned: nil)
        let vault = session.vault
        let finished = Flag()
        let secretNote = secretNote
        await withCheckedContinuation { (running: CheckedContinuation<Void, Never>) in
            Thread {
                try? vault.lockGate.write(to: secretNote) {
                    running.resume()
                    Thread.sleep(forTimeInterval: 0.5)
                    finished.set()
                }
            }.start()
        }
        await session.recoverLockTransitions()
        #expect(finished.value, "the recovery did not touch the files before the running save ended")
        #expect(!vault.lockGate.isLocking(secretNote), "the hold ends with the recovery")
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var flag = false
        func set() { lock.lock(); flag = true; lock.unlock() }
        var value: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    }

    @Test func aMarkWithoutAPlanAcceptsOnlyTheAttachmentsOfItsOperation() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        _ = try crashedLock(folder, session, planned: nil)
        try addLink(folder)
        await session.recoverLockTransitions()
        #expect(!folder.exists(secretNote + ".n62lock"))
        #expect(folder.exists("attachments/new.png"))
    }

    @Test func aNoteWithTheLinksOfTheOperationIsStillLocked() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        let journal = try crashedLock(folder, session, planned: [secretNote: [pic]])
        await session.recoverLockTransitions()
        #expect(folder.exists(secretNote + ".n62lock"))
        #expect(!folder.exists(secretNote))
        #expect(folder.exists(pic + ".n62lock"))
        #expect(journal.pending().isEmpty)
        #expect(!journal.records().contains { $0.kind == .cancel })
    }

    @Test func anAttachmentAnotherNoteUsesNowIsNotEncryptedAway() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.write("Other.md", "# Other\n\n![[pic.png]]\n")
        _ = try crashedLock(folder, session, planned: [secretNote: [pic]])
        await session.recoverLockTransitions()
        #expect(folder.exists(pic), "the other note keeps its image")
        #expect(!folder.exists(pic + ".n62lock"))
    }

    @Test func anAttachmentAnotherProtectedNoteUsesIsNotReleasedByARecoveredUnlock() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try await session.lockNote(secretNote)
        try folder.write("Other.md", "# Other\n\n![[pic.png]]\n")
        await session.reload()
        try await session.lockNote("Other.md")
        let journal = session.lockJournal
        let record = try LockJournalRecord.transition(
            .unlock, items: [.init(from: pic + ".n62lock", to: pic, isAttachment: true)], device: "mac-test")
        try journal.beginPending(record)
        await session.recoverLockTransitions()
        #expect(!folder.exists(pic), "Other.md is still protected and needs it encrypted")
        #expect(folder.exists(pic + ".n62lock"))
        #expect(journal.pending().isEmpty)
    }

    /// A note of the operation that stays protected (its plain name is taken) does not keep the attachment of
    /// another note of it: only a protected note that links to the attachment does.
    @Test func aRecoveredUnlockReleasesTheAttachmentOfADecryptedNoteBesideAKeptOne() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.write("B.md", "# B\n\nplain\n")
        await session.reload()
        try await session.lockNote(secretNote)
        try await session.lockNote("B.md")
        // The interrupted run decrypted Secret.md; a plain B.md appeared where B.md.n62lock would go.
        try folder.write(secretNote, "# Secret\n\n\(secret)\n\n![[pic.png]]\n")
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(secretNote + ".n62lock"))
        try folder.write("B.md", "# B\n\nanother\n")
        let record = try LockJournalRecord.transition(
            .unlock,
            items: [
                .init(from: secretNote + ".n62lock", to: secretNote), .init(from: "B.md.n62lock", to: "B.md"),
                .init(from: pic + ".n62lock", to: pic, isAttachment: true),
            ], device: "mac-test")
        try session.lockJournal.beginPending(record)
        await session.reload()
        try await session.locks.unlock(password: "pw")
        await session.recoverLockTransitions()
        #expect(folder.exists(pic), "no protected note links to it")
        #expect(!folder.exists(pic + ".n62lock"))
        #expect(folder.exists("B.md.n62lock"))
    }

    @Test func aLockThatMeetsAnEncryptedFileOfAnotherDeviceIsWithdrawn() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        // The encrypted file was there before the lock began (it is not ours) and cannot be shown to be the same.
        try folder.writeBytes(secretNote + ".n62lock", Array("N62LOCK 1\nforeign".utf8))
        let record = try LockJournalRecord.transition(
            .lock, items: [.init(from: secretNote, to: secretNote + ".n62lock")], device: "mac-test")
        try session.lockJournal.beginPending(
            record, existingTargets: [secretNote + ".n62lock"], covered: [secretNote: [pic]])
        await session.recoverLockTransitions()
        #expect(folder.exists(secretNote), "the readable note stays")
        #expect(session.lockJournal.pending().isEmpty)
        let cancel = session.lockJournal.records().first { $0.kind == .cancel }
        #expect(cancel?.cancels == record.id && cancel?.items.map(\.from) == [secretNote])
    }
}

import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The recovery of an interrupted lock has the guarantees of the regular one: no note is locked while an attachment
/// it links to is neither protected nor reported, and a failure that cannot be handled keeps the mark.
@MainActor
@Suite struct LockRecoveryFailureTests {
    private let secretNote = "Secret.md"
    private let pic = "attachments/pic.png"
    private let copy = "attachments/pic-2.png.n62lock"

    private func vault() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write(secretNote, "# Secret\n\n\(secret)\n\n![[pic.png]]\n")
        try folder.write("Other.md", "# Other\n\n![[pic.png]]\n")
        try folder.writeBytes(pic, imageBytes("a"))
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return (folder, session)
    }

    private func begin(
        _ session: VaultSession, items: [LockJournalRecord.Item], existing: Set<String> = []
    ) throws -> LockJournalRecord {
        let record = try LockJournalRecord.transition(.lock, items: items, device: "mac-test")
        try session.lockJournal.beginPending(record, existingTargets: existing, covered: [secretNote: [pic]])
        return record
    }

    private func recover(
        _ session: VaultSession, sizeLimit: Int? = nil, read: (@Sendable (URL) -> Data?)? = nil,
        append: (@Sendable (LockJournalStorage, LockJournalRecord) -> Bool)? = nil, locked: Bool = false
    ) throws -> VaultSession.RecoveryResult {
        let key = try session.locks.publicKey()
        let unlocked = locked ? nil : session.locks.currentSession
        let reading = read ?? VaultSession.RecoveryIO.read
        let appending = append ?? VaultSession.RecoveryIO.append
        return AttachmentProtection.$sizeLimit.withValue(sizeLimit ?? LockedAttachment.maximumPlainSize) {
            VaultSession.RecoveryIO.$read.withValue(reading) {
                VaultSession.RecoveryIO.$append.withValue(appending) {
                    VaultSession.recoverPending(
                        vault: session.vault, journal: session.lockJournal, key: key, session: unlocked)
                }
            }
        }
    }

    private var sharedLock: [LockJournalRecord.Item] {
        [
            .init(from: pic, to: copy, mode: .copy, isAttachment: true),
            .init(from: secretNote, to: secretNote + ".n62lock"),
        ]
    }

    /// An unlock split into parts: the part with the attachment is not done while the note of another part cannot be
    /// decrypted yet, or the attachment would stay encrypted for ever once the note is readable.
    @Test func aPartWithOnlyAttachmentsWaitsForTheUnresolvedNoteOfItsOperation() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.remove(secretNote)
        try folder.writeBytes(secretNote + ".n62lock", Array("N62LOCK 1\nnot a container\n".utf8))
        let key = try session.locks.publicKey()
        let unlocked = try #require(session.locks.currentSession)
        _ = try AttachmentProtection.encryptInPlace(vault: session.vault, path: pic, key: key, session: unlocked).get()
        let notePart = try LockJournalRecord.transition(
            .unlock, items: [.init(from: secretNote + ".n62lock", to: secretNote)], device: "mac-test")
        let picPart = try LockJournalRecord.transition(
            .unlock, items: [.init(from: pic + ".n62lock", to: pic, isAttachment: true)], device: "mac-test")
        try session.lockJournal.beginPending(notePart, existingTargets: [], operation: "op", part: 0, covered: [:])
        try session.lockJournal.beginPending(picPart, existingTargets: [], operation: "op", part: 1, covered: [:])

        _ = try recover(session)
        #expect(
            Set(session.lockJournal.pending().map(\.record.id)) == [notePart.id, picPart.id],
            "no part is done while the operation is not")
        #expect(folder.exists(pic + ".n62lock"), "the attachment waits for the note")
    }

    /// A note whose lock an earlier recovery withdrew is not locked by a later one, even when what refused it is
    /// gone: the other devices ignore the withdrawn transition and would keep its readable copy.
    @Test func aWithdrawnItemIsNotLockedByALaterRecovery() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        let item = LockJournalRecord.Item(from: secretNote, to: secretNote + ".n62lock")
        let record = try begin(session, items: [item])
        let cancel = try LockJournalRecord.cancel(
            [item], of: record.id, device: "mac-test", time: session.lockJournal.causalTime())
        try session.lockJournal.append(cancel)
        try folder.write(secretNote, "# Secret\n\n\(secret)\n")  // what refused it is gone

        _ = try recover(session)
        #expect(folder.exists(secretNote), "the withdrawn note stays as it is")
        #expect(!folder.exists(secretNote + ".n62lock"))
    }

    @Test func aCopyThatCannotBeMadeIsReportedAndTheOriginalStaysReadable() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        _ = try begin(session, items: sharedLock)
        // The attachment grew past the limit between the crash and the restart.
        let result = try recover(session, sizeLimit: 1)
        #expect(result.readable == [pic], "the lock is not silent about the attachment that stays readable")
        #expect(folder.exists(pic) && !folder.exists(copy))
        #expect(session.lockJournal.pending().isEmpty)
    }

    @Test func aCopyThatCanBeMadeIsMadeAndTheNoteIsRedirected() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        _ = try begin(session, items: sharedLock)
        let result = try recover(session)
        #expect(result.readable.isEmpty && result.changed)
        #expect(folder.exists(copy) && folder.exists(pic), "Other.md keeps its image")
        #expect(folder.exists(secretNote + ".n62lock"))
    }

    /// A copy that does not parse is written again only when it is the file the interrupted run left (its stamp is
    /// the recorded one); any other may be a newer version of someone else.
    @Test func aHalfWrittenCopyIsWrittenAgainOnlyWhenItIsTheFileTheRunLeft() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.writeBytes(copy, Array("N62LOCK".utf8))  // the run stopped in the middle of the write
        let record = try begin(session, items: sharedLock)
        let result = try recover(session)
        #expect(result.readable == [pic], "reported, and the file is not touched")
        #expect(try fileBytes(folder, copy) == Data("N62LOCK".utf8))

        let (other, witnessed) = try await vault()
        defer { witnessed.stop() }
        try other.writeBytes(copy, Array("N62LOCK".utf8))
        let mark = try begin(witnessed, items: sharedLock)
        witnessed.lockJournal.recordPublished(
            id: mark.id, path: copy, file: other.url.appendingPathComponent(copy))
        let done = try recover(witnessed)
        #expect(done.readable.isEmpty)
        let bytes = try fileBytes(other, copy)
        #expect(bytes.count > 20, "a whole container, not the stub")
        #expect(
            try witnessed.locks.currentSession?.decrypt(bytes) == fileBytesOrEmpty(other, pic),
            "the copy holds the image")
        _ = record
    }

    /// An encrypted target of a lock that does not parse and is not the recorded file stays, and is reported.
    @Test func anUnparsableTargetThatIsNotTheRecordedFileIsKept() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent("Other.md"))  // pic is not shared
        let items: [LockJournalRecord.Item] = [
            .init(from: pic, to: pic + ".n62lock", isAttachment: true),
            .init(from: secretNote, to: secretNote + ".n62lock"),
        ]
        _ = try begin(session, items: items)
        try folder.writeBytes(pic + ".n62lock", Array("N62LOCK 1\nnewer".utf8))
        let result = try recover(session)
        #expect(result.kept == [pic + ".n62lock"])
        #expect(try fileBytes(folder, pic + ".n62lock") == Data("N62LOCK 1\nnewer".utf8))
        #expect(folder.exists(pic))
    }

    /// After a restart the notes are locked: a copy of the right key that the journal did not see written may have
    /// been replaced meanwhile, so nothing is redirected to it until its content can be compared.
    @Test func anUnwitnessedCopyWaitsUntilTheNotesAreUnlocked() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        let other = try LockedFile.encrypt(Data(imageBytes("b")), to: session.locks.publicKey())
        try folder.writeBytes(copy, Array(other))  // a container of the same key, not of this image
        let record = try begin(session, items: sharedLock)
        _ = try recover(session, locked: true)
        #expect(session.lockJournal.pending().map(\.record.id) == [record.id], "the mark waits")
        #expect(folder.exists(secretNote) && !folder.exists(secretNote + ".n62lock"), "the note is not locked")
        #expect(try folder.readText(secretNote).contains("![[pic.png]]"), "no link points to the copy")
    }

    @Test func anAttachmentThatCannotBeEncryptedNowStaysReadableAndIsReported() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.write("Other.md", "# Other\n")  // the attachment is exclusive
        let record = try begin(
            session,
            items: [
                .init(from: pic, to: pic + ".n62lock", isAttachment: true),
                .init(from: secretNote, to: secretNote + ".n62lock"),
            ])
        let result = try recover(session, sizeLimit: 1)
        #expect(result.readable == [pic])
        #expect(folder.exists(pic) && !folder.exists(pic + ".n62lock"))
        #expect(session.lockJournal.pending().isEmpty, "it does not wait for ever behind the note")
        let cancel = session.lockJournal.records().first { $0.kind == .cancel }
        #expect(cancel?.cancels == record.id && cancel?.items.map(\.from) == [pic])
    }

    /// What the message about an attachment that stayed readable tells the person to do (#1618).
    @Test func removingTheProtectionAndProtectingAgainEncryptsTheAttachmentThatStayedReadable() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.write("Other.md", "# Other\n")
        _ = try begin(
            session,
            items: [
                .init(from: pic, to: pic + ".n62lock", isAttachment: true),
                .init(from: secretNote, to: secretNote + ".n62lock"),
            ])
        _ = try recover(session, sizeLimit: 1)
        #expect(folder.exists(secretNote + ".n62lock") && folder.exists(pic), "only the attachment is readable")

        await session.reload()
        _ = try await session.unlockNotePermanently(secretNote + ".n62lock")
        let report = try await session.lockNote(secretNote)
        #expect(report.issues.isEmpty)
        #expect(folder.exists(secretNote + ".n62lock") && folder.exists(pic + ".n62lock") && !folder.exists(pic))
    }

    @Test func aNoteIsNotLockedWhileItsAttachmentStillWaits() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.write("Other.md", "# Other\n")
        // An encrypted file of ours that cannot be read now: nothing is known about it, the decision waits.
        try folder.writeBytes(pic + ".n62lock", Array("N62LOCK 1\npartial".utf8))
        _ = try begin(
            session,
            items: [
                .init(from: pic, to: pic + ".n62lock", isAttachment: true),
                .init(from: secretNote, to: secretNote + ".n62lock"),
            ])
        _ = try recover(session, read: { $0.lastPathComponent.hasSuffix(".n62lock") ? nil : try? Data(contentsOf: $0) })
        #expect(folder.exists(pic) && folder.exists(pic + ".n62lock"), "nothing is removed on a guess")
        #expect(!folder.exists(secretNote + ".n62lock"), "the note waits for its attachment")
        #expect(!session.lockJournal.pending().isEmpty)
    }

    @Test func aRecordThatCannotBeWrittenKeepsTheMarkAndChangesNothing() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        _ = try begin(session, items: sharedLock)
        // A file where the journal directory should be: no record can be written there.
        let directory = folder.url.appendingPathComponent(".note62/lock-journal")
        try? FileManager.default.removeItem(at: directory)
        try Data("not a directory".utf8).write(to: directory)
        _ = try recover(session)
        #expect(!folder.exists(secretNote + ".n62lock") && !folder.exists(copy))
        #expect(!session.lockJournal.pending().isEmpty)
    }

    @Test func aWithdrawalThatCannotBeWrittenKeepsTheMark() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.write("Other.md", "# Other\n")
        let record = try begin(session, items: [.init(from: secretNote, to: secretNote + ".n62lock")])
        try session.lockJournal.append(record)
        // The note got a link the plan did not cover: it is refused and the lock is withdrawn.
        try folder.write(secretNote, "# Secret\n\n\(secret)\n\n![[pic.png]]\n\n![[new.png]]\n")
        try folder.writeBytes("attachments/new.png", imageBytes("b"))
        // Writing the withdrawal fails (the record itself is there already).
        _ = try recover(session, append: { _, _ in false })
        #expect(folder.exists(secretNote) && !folder.exists(secretNote + ".n62lock"))
        #expect(!session.lockJournal.pending().isEmpty, "the withdrawal is written again later")
    }

    @Test func aWithdrawalThatFailedInTheRegularLockKeepsTheMarkUntilTheRecoveryPublishesIt() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.write("Other.md", "# Other\n")
        let record = try begin(session, items: [.init(from: secretNote, to: secretNote + ".n62lock")])
        try session.lockJournal.append(record)
        let journal = session.lockJournal
        // The lock of the note failed and the journal cannot be written now: the withdrawal is not published.
        let unwritten = VaultSession.RecoveryIO.$append.withValue(
            { _, _ in false },
            operation: { VaultSession.cancelUnfinished(journal, [record], failed: [secretNote], device: "mac-test") })
        #expect(unwritten == [record.id])
        VaultSession.finishTransitions(journal, [record], keeping: unwritten)
        #expect(journal.pending().map(\.record.id) == [record.id], "the mark stays")
        #expect(!journal.records().contains { $0.kind == .cancel })

        // The journal works again: the next recovery publishes the withdrawal and the mark goes.
        try folder.write(secretNote, "# Secret\n\n\(secret)\n\n![[pic.png]]\n\n![[new.png]]\n")
        try folder.writeBytes("attachments/new.png", imageBytes("b"))
        _ = try recover(session)
        let cancel = journal.records().first { $0.kind == .cancel }
        #expect(cancel?.cancels == record.id && cancel?.items.map(\.from) == [secretNote])
        #expect(journal.pending().isEmpty)
        #expect(folder.exists(secretNote) && !folder.exists(secretNote + ".n62lock"))
    }

    /// The regular lock (`runLock`) end to end: a note whose encrypted file belongs to someone else is not locked, the
    /// withdrawal cannot be written, so the mark stays and the recovery publishes the withdrawal.
    @Test func theRegularLockKeepsTheMarkOfAWithdrawalItCouldNotPublish() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.write("Plain.md", "# Plain\n\n\(secret)\n")
        try folder.writeBytes("Plain.md.n62lock", Array("N62LOCK 1\nforeign".utf8))
        await session.reload()
        let job = VaultSession.LockJobInput(
            vault: session.vault, tree: session.root, paths: ["Plain.md"], plan: AttachmentProtectionPlan(),
            choice: .keepReadable, copyNames: [:], key: try session.locks.publicKey(),
            session: session.locks.currentSession, device: "mac-test")
        let journal = session.lockJournal
        let result = VaultSession.RecoveryIO.$append.withValue(
            { _, _ in false }, operation: { VaultSession.runLock(job) })
        guard case .done(let outcomes, _) = result else {
            Issue.record("the lock ran")
            return
        }
        #expect(outcomes.allSatisfy { (try? $0.1.get()) == nil }, "the note is not locked")
        #expect(folder.exists("Plain.md"))
        #expect(journal.pending().count == 1, "the mark stays: the withdrawal is not published")
        #expect(!journal.records().contains { $0.kind == .cancel })

        _ = try recover(session)  // the journal works again
        #expect(journal.records().contains { $0.kind == .cancel })
        #expect(journal.pending().isEmpty)
        #expect(folder.exists("Plain.md"))
    }

    @Test func aWithdrawalThatWasWrittenLetsTheMarkGo() async throws {
        // The folder is kept to the end: dropping it would delete the vault in the middle of the test.
        let (folder, session) = try await vault()
        defer { withExtendedLifetime(folder) { session.stop() } }
        let record = try begin(session, items: [.init(from: secretNote, to: secretNote + ".n62lock")])
        try session.lockJournal.append(record)
        let unwritten = VaultSession.cancelUnfinished(
            session.lockJournal, [record], failed: [secretNote], device: "mac-test")
        #expect(unwritten.isEmpty)
        VaultSession.finishTransitions(session.lockJournal, [record], keeping: unwritten)
        #expect(session.lockJournal.pending().isEmpty)
    }

    private func fileBytesOrEmpty(_ folder: TempFolder, _ path: String) -> Data {
        (try? fileBytes(folder, path)) ?? Data()
    }
}

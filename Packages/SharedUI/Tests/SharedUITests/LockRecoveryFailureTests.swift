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

    private func recover(_ session: VaultSession, sizeLimit: Int? = nil) throws -> VaultSession.RecoveryResult {
        let key = try session.locks.publicKey()
        let unlocked = session.locks.currentSession
        return AttachmentProtection.$sizeLimit.withValue(sizeLimit ?? LockedAttachment.maximumPlainSize) {
            VaultSession.recoverPending(vault: session.vault, journal: session.lockJournal, key: key, session: unlocked)
        }
    }

    private var sharedLock: [LockJournalRecord.Item] {
        [
            .init(from: pic, to: copy, mode: .copy, isAttachment: true),
            .init(from: secretNote, to: secretNote + ".n62lock"),
        ]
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

    @Test func aHalfWrittenCopyIsWrittenAgain() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.writeBytes(copy, Array("N62LOCK".utf8))  // the run stopped in the middle of the write
        _ = try begin(session, items: sharedLock)
        let result = try recover(session)
        #expect(result.readable.isEmpty)
        let bytes = try fileBytes(folder, copy)
        #expect(bytes.count > 20, "a whole container, not the stub")
        #expect(
            try session.locks.currentSession?.decrypt(bytes) == fileBytesOrEmpty(folder, pic),
            "the copy holds the image")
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

    @Test func aNoteIsNotLockedWhileItsAttachmentStillWaits() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        try folder.write("Other.md", "# Other\n")
        // An encrypted file of ours that cannot be read now: nothing is known about it, the decision waits.
        try folder.writeBytes(pic + ".n62lock", Array("N62LOCK 1\npartial".utf8))
        let file = folder.url.appendingPathComponent(pic + ".n62lock")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        _ = try begin(
            session,
            items: [
                .init(from: pic, to: pic + ".n62lock", isAttachment: true),
                .init(from: secretNote, to: secretNote + ".n62lock"),
            ])
        _ = try recover(session)
        #expect(folder.exists(pic) && folder.exists(pic + ".n62lock"), "nothing is removed on a guess")
        #expect(!folder.exists(secretNote + ".n62lock"), "the note waits for its attachment")
        #expect(!session.lockJournal.pending().isEmpty)
    }

    @Test func aRecordThatCannotBeWrittenKeepsTheMarkAndChangesNothing() async throws {
        let (folder, session) = try await vault()
        defer { session.stop() }
        _ = try begin(session, items: sharedLock)
        let directory = folder.url.appendingPathComponent(".note62/lock-journal")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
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
        let directory = folder.url.appendingPathComponent(".note62/lock-journal")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        _ = try recover(session)
        #expect(folder.exists(secretNote) && !folder.exists(secretNote + ".n62lock"))
        #expect(!session.lockJournal.pending().isEmpty, "the withdrawal is written again later")
    }

    private func fileBytesOrEmpty(_ folder: TempFolder, _ path: String) -> Data {
        (try? fileBytes(folder, path)) ?? Data()
    }
}

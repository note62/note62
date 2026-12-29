import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// What changes between the plan of a lock and the lock itself, and the order of records written in one second.
@MainActor
@Suite struct ProtectedAttachmentsRaceTests {
    private func start(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices())
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return session
    }

    private func job(
        _ session: VaultSession, plan: AttachmentProtectionPlan, paths: [String]
    ) throws -> VaultSession.LockJobInput {
        VaultSession.LockJobInput(
            vault: session.vault, tree: session.root, paths: paths, plan: plan, choice: .copy, copyNames: [:],
            key: try session.locks.publicKey(), session: nil, device: "mac-test")
    }

    @Test func aLinkAddedAfterThePlanRefusesTheLockAndChangesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        try folder.writeBytes("attachments/late.png", imageBytes("late"))
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Secret.md"])
        #expect(plan.exclusive == ["attachments/pic.png"])
        // The note is edited after the plan: it links to one more attachment.
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n\n![](attachments/late.png)\n")
        let input = try job(session, plan: plan, paths: ["Secret.md"])
        guard case .done(let outcomes, _) = VaultSession.runLock(input) else {
            Issue.record("the job must finish")
            return
        }
        #expect(outcomes.allSatisfy { (try? $0.1.get()) == nil })
        #expect(folder.exists("Secret.md") && !folder.exists("Secret.md.n62lock"))
        #expect(folder.exists("attachments/pic.png") && folder.exists("attachments/late.png"))
        #expect(session.lockJournal.records().isEmpty)
    }

    @Test func aNoteThatStillMatchesThePlanIsLocked() async throws {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Secret.md"])
        // A link that was removed (or text that changed) after the plan needs nothing more.
        try folder.write("Secret.md", "# Secret changed\n\n![](attachments/pic.png)\n")
        guard case .done(let outcomes, _) = VaultSession.runLock(try job(session, plan: plan, paths: ["Secret.md"]))
        else {
            Issue.record("the job must finish")
            return
        }
        #expect(outcomes.allSatisfy { (try? $0.1.get()) != nil })
        #expect(folder.exists("Secret.md.n62lock") && folder.exists("attachments/pic.png.n62lock"))
    }

    @Test func aLockAndAnUnlockInTheSameSecondKeepTheirOrder() async throws {
        let folder = try TempFolder()
        let session = try await start(folder)
        defer { session.stop() }
        let journal = session.lockJournal
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        let item = LockJournalRecord.Item(from: "A.md", to: "A.md.n62lock")
        let back = LockJournalRecord.Item(from: "A.md.n62lock", to: "A.md")
        let lock = try #require(
            try VaultSession.beginTransitions(
                journal, .lock, [item], vault: session.vault, device: "mac-test", now: moment
            ).first)
        // The same second, and then a clock that went back: the order is still the order of the writes.
        let unlock = try #require(
            try VaultSession.beginTransitions(
                journal, .unlock, [back], vault: session.vault, device: "mac-test", now: moment
            ).first)
        let again = try #require(
            try VaultSession.beginTransitions(
                journal, .lock, [item], vault: session.vault, device: "mac-test", now: moment.addingTimeInterval(-60)
            ).first)
        #expect(lock.time < unlock.time && unlock.time < again.time)
        #expect(journal.records().map(\.id) == [lock.id, unlock.id, again.id])
    }

    @Test func aRecordMuchLaterThanTheNewestOneKeepsItsOwnClock() async throws {
        let folder = try TempFolder()
        let session = try await start(folder)
        defer { session.stop() }
        let moment = Date(timeIntervalSince1970: 1_800_000_000)
        let item = LockJournalRecord.Item(from: "A.md", to: "A.md.n62lock")
        _ = try VaultSession.beginTransitions(
            session.lockJournal, .lock, [item], vault: session.vault, device: "mac-test", now: moment)
        let later = moment.addingTimeInterval(3600)
        let back = LockJournalRecord.Item(from: "A.md.n62lock", to: "A.md")
        let record = try #require(
            try VaultSession.beginTransitions(
                session.lockJournal, .unlock, [back], vault: session.vault, device: "mac-test", now: later
            ).first)
        #expect(record.time == later)
    }

    @Test func anUnreadableNoteMakesEveryAttachmentShared() async throws {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n")
        try folder.write("Other.md", "# Other\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        let session = try await start(folder)
        defer { session.stop() }
        // The other note cannot be read as text (a directory in its place for the reader).
        try FileManager.default.setAttributes(
            [.posixPermissions: 0], ofItemAtPath: folder.url.appendingPathComponent("Other.md").path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: folder.url.appendingPathComponent("Other.md").path)
        }
        let plan = await session.attachmentPlan(forLocking: ["Secret.md"])
        #expect(plan.exclusive.isEmpty)
        #expect(plan.shared.map(\.path) == ["attachments/pic.png"])
    }

    @Test func anAttachmentThatAppearedAfterThePlanTogetherWithItsLinkRefusesTheLock() async throws {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Secret.md"])
        let input = try job(session, plan: plan, paths: ["Secret.md"])  // the tree is the one of the plan
        // Another window or program adds the file and the link after the tree was captured.
        try folder.writeBytes("attachments/new.png", imageBytes("new"))
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n\n![](attachments/new.png)\n")
        guard case .done(let outcomes, _) = VaultSession.runLock(input) else {
            Issue.record("the job must finish")
            return
        }
        #expect(outcomes.allSatisfy { (try? $0.1.get()) == nil })
        #expect(folder.exists("Secret.md") && folder.exists("attachments/new.png"))
        #expect(!folder.exists("attachments/pic.png.n62lock"))
    }

    @Test func aLinkAddedByAProtectedNoteAfterTheReleasePlanKeepsTheAttachmentEncrypted() async throws {
        let folder = try TempFolder()
        try folder.write("Private/One.md", "# One\n\n![](attachments/pic.png)\n")
        try folder.write("Private/Two.md", "# Two\n\nnothing\n")
        try folder.writeBytes("Private/attachments/pic.png", imageBytes("a"))
        let session = try await start(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        // The notes stay locked, the folder mark goes: in a folder that stays protected nothing is released.
        try LockedFolderStorage(vaultRoot: folder.url).unmark("Private")
        try await session.locks.unlock(password: "pw")
        let unlocked = try #require(session.locks.currentSession)
        let release = AttachmentProtection.planRelease(
            vault: session.vault, tree: session.root, notes: ["Private/One.md.n62lock"], session: unlocked)
        #expect(release.release == ["Private/attachments/pic.png.n62lock"])
        // Two (still protected, maybe open in the same session) gets a link to the attachment meanwhile.
        let text = Data("# Two\n\n![](attachments/pic.png)\n".utf8)
        let sealed = try LockedFile.encrypt(text, to: try session.locks.publicKey())
        try sealed.write(to: folder.url.appendingPathComponent("Private/Two.md.n62lock"))
        let input = VaultSession.UnlockJobInput(
            vault: session.vault, paths: ["Private/One.md.n62lock"], release: release.release, owners: release.owners,
            issues: release.issues, session: unlocked, device: "mac-test")
        guard case .done(_, let report) = VaultSession.runUnlock(input) else {
            Issue.record("the job must finish")
            return
        }
        #expect(report.released.isEmpty)
        #expect(folder.exists("Private/attachments/pic.png.n62lock") && !folder.exists("Private/attachments/pic.png"))
        #expect(folder.exists("Private/One.md"))
    }

    private func sharedLaterFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n")
        try folder.write("Public.md", "# Public\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        return folder
    }

    @Test func anAttachmentAnotherNoteLinksToAfterThePlanIsNotEncryptedAway() async throws {
        let folder = try sharedLaterFolder()
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Secret.md"])
        #expect(plan.exclusive == ["attachments/pic.png"])
        let input = try job(session, plan: plan, paths: ["Secret.md"])
        // Another window, an editor or a synchronization lets Public.md use the picture meanwhile.
        try folder.write("Public.md", "# Public\n\n![](attachments/pic.png)\n")
        guard case .done(let outcomes, _) = VaultSession.runLock(input) else {
            Issue.record("the job must finish")
            return
        }
        #expect(outcomes.allSatisfy { (try? $0.1.get()) == nil }, "the lock is refused as a whole")
        #expect(folder.exists("attachments/pic.png") && !folder.exists("attachments/pic.png.n62lock"))
        #expect(folder.exists("Secret.md"))
    }

    @Test func aBatchWithOneAttachmentSharedLaterIsRefusedWhole() async throws {
        let folder = try sharedLaterFolder()
        try folder.write("Other.md", "# Other\n\n![](attachments/own.png)\n")
        try folder.writeBytes("attachments/own.png", imageBytes("o"))
        let session = try await start(folder)
        defer { session.stop() }
        let plan = await session.attachmentPlan(forLocking: ["Secret.md", "Other.md"])
        let input = try job(session, plan: plan, paths: ["Secret.md", "Other.md"])
        try folder.write("Public.md", "# Public\n\n![](attachments/own.png)\n")
        guard case .done(let outcomes, _) = VaultSession.runLock(input) else {
            Issue.record("the job must finish")
            return
        }
        #expect(outcomes.count == 2 && outcomes.allSatisfy { (try? $0.1.get()) == nil })
        #expect(folder.exists("attachments/pic.png") && folder.exists("attachments/own.png"))
        #expect(folder.exists("Secret.md") && folder.exists("Other.md"))
    }

    @Test func anUnreadableNoteCountsAsASharerWhenTheOwnershipIsCheckedAgain() async throws {
        let folder = try sharedLaterFolder()
        let session = try await start(folder)
        defer { session.stop() }
        let tree = session.root
        let path = folder.url.appendingPathComponent("Public.md")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)  // not readable as a note
        let shared = AttachmentProtection.sharedNow(
            paths: ["attachments/pic.png"], vault: session.vault, tree: tree, locking: ["Secret.md"])
        #expect(shared == ["attachments/pic.png"])
    }
}

import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Renaming, moving and trashing locked notes in an unlocked session (docs/16, docs/09): links in them and to them
/// are fixed, the result stays encrypted, and a locked session refuses with an offer to unlock.
@MainActor
final class LockRequests {
    var results: [Bool] = []
}

@MainActor
@Suite(.serialized) struct LockedItemsRefactorTests {
    private static let marker = "MARKER-ZAMCENY-TEXT-4711"

    /// A vault with a locked `Inbox/Secret.md` (links to a plain note, an attachment and a name), a plain note that
    /// links to it, and the session unlocked.
    private func fixture(indexed: Bool = true) async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write("Work/Plan.md", "# Plan\n")
        try folder.write(
            "Inbox/Secret.md",
            "# Secret \(Self.marker)\n\nSee [plan](../Work/Plan.md) and [[Plan]].\n\n![pic](attachments/pic.png)\n")
        try folder.writeBytes("Inbox/attachments/pic.png", [0x89, 0x50, 0x4E, 0x47])
        try folder.write("Other.md", "By path [s](Inbox/Secret.md) and by name [[Secret]].\n")
        let session = try await makeLockSession(folder, services: lockServices(), indexed: indexed)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Inbox/Secret.md")
        try await session.locks.unlock(password: "pw")
        await session.reload()
        await session.waitForIndex()
        return (folder, session)
    }

    private func text(_ session: VaultSession, _ folder: TempFolder, _ path: String) throws -> String {
        let plain = try #require(session.locks.currentSession).decrypt(try fileBytes(folder, path))
        return String(bytes: plain, encoding: .utf8) ?? ""
    }

    @Test(.timeLimit(.minutes(1)))
    func aLockedSessionRefusesAndOffersToUnlock() async throws {
        let (folder, session) = try await fixture()
        defer { session.stop() }
        session.lockNotes()
        #expect(session.needsUnlock(toChange: "Inbox/Secret.md.n62lock"))
        #expect(session.needsUnlock(toChange: "Inbox"))
        #expect(!session.needsUnlock(toChange: "Work/Plan.md"))
        await #expect(throws: RefactorError.lockedNote) {
            _ = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Work"))
        }
        await #expect(throws: RefactorError.lockedNote) {
            _ = try await session.planRefactor(.rename(path: "Inbox", name: "Mailbox"))
        }
        await #expect(throws: ItemError.lockedNote) { try await session.moveToTrash("Inbox/Secret.md.n62lock") }
        await #expect(throws: ItemError.lockedNote) { try await session.moveToTrash("Inbox") }
        #expect(session.trashRequest(for: "Inbox/Secret.md.n62lock") == .refused(.lockedNote))
        #expect(folder.exists("Inbox/Secret.md.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aLockedNoteMovesWithItsLinksAndStaysEncrypted() async throws {
        let (folder, session) = try await fixture()
        defer { session.stop() }
        let preview = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Archive/Deep"))
        #expect(preview.lockedNoteCount == 0, "The locked notes were read, there is nothing left unfixed")
        let outcome = try await session.applyRefactor(preview)
        #expect(outcome.destination == "Archive/Deep/Secret.md.n62lock")
        #expect(folder.exists("Archive/Deep/Secret.md.n62lock") && !folder.exists("Inbox/Secret.md.n62lock"))
        // The attachment only the note uses goes with it; the link is the same relative one.
        #expect(folder.exists("Archive/Deep/attachments/pic.png.n62lock"))
        let moved = try text(session, folder, "Archive/Deep/Secret.md.n62lock")
        #expect(moved.contains("[plan](../../Work/Plan.md)"))
        #expect(moved.contains("![pic](attachments/pic.png)"))
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Other.md"), encoding: .utf8)
                == "By path [s](Archive/Deep/Secret.md) and by name [[Secret]].\n")
        // Nothing readable on the disk (the vault, the index) or in the undo.
        #expect(filesContaining(Self.marker, below: folder.url).isEmpty)
        #expect(session.lastRefactor == nil, "The receipt would keep the text of the locked note")
        #expect(session.latestUndo == nil)
        // After the lock the note is still there and can be unlocked again.
        session.lockNotes()
        try await session.locks.unlock(password: "pw")
        #expect(try text(session, folder, "Archive/Deep/Secret.md.n62lock").contains(Self.marker))
    }

    @Test(.timeLimit(.minutes(1)))
    func aLockedNoteIsRenamedAndTheLinksToItsNameFollow() async throws {
        let (folder, session) = try await fixture()
        defer { session.stop() }
        let preview = try await session.planRefactor(.rename(path: "Inbox/Secret.md.n62lock", name: "Hidden"))
        let outcome = try await session.applyRefactor(preview)
        #expect(outcome.destination == "Inbox/Hidden.md.n62lock")
        #expect(folder.exists("Inbox/Hidden.md.n62lock"))
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Other.md"), encoding: .utf8)
                == "By path [s](Inbox/Hidden.md) and by name [[Hidden]].\n")
        #expect(filesContaining(Self.marker, below: folder.url).isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFolderWithLockedNotesMoves() async throws {
        let (folder, session) = try await fixture()
        defer { session.stop() }
        let preview = try await session.planRefactor(.rename(path: "Inbox", name: "Mailbox"))
        try await session.applyRefactor(preview)
        #expect(folder.exists("Mailbox/Secret.md.n62lock") && folder.exists("Mailbox/attachments/pic.png.n62lock"))
        let moved = try text(session, folder, "Mailbox/Secret.md.n62lock")
        #expect(moved.contains("[plan](../Work/Plan.md)"))
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Other.md"), encoding: .utf8)
                == "By path [s](Mailbox/Secret.md) and by name [[Secret]].\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func aLockedNoteGoesToTheTrashWithItsOwnAttachmentsAndComesBack() async throws {
        let (folder, session) = try await fixture()
        defer { session.stop() }
        let trashed = try await session.moveToTrash("Inbox/Secret.md.n62lock")
        #expect(!folder.exists("Inbox/Secret.md.n62lock") && !folder.exists("Inbox/attachments/pic.png.n62lock"))
        #expect(folder.exists(trashed.trashPath))
        #expect(trashed.others.map(\.path) == ["Inbox/attachments/pic.png.n62lock"])
        #expect(filesContaining(Self.marker, below: folder.url).isEmpty)
        try await session.restoreLastTrashed()
        #expect(folder.exists("Inbox/Secret.md.n62lock") && folder.exists("Inbox/attachments/pic.png.n62lock"))
        #expect(try text(session, folder, "Inbox/Secret.md.n62lock").contains(Self.marker))
    }

    @Test(.timeLimit(.minutes(1)))
    func anAttachmentAnotherLockedNoteUsesStaysWhenTheNoteIsTrashed() async throws {
        let (folder, session) = try await fixture()
        defer { session.stop() }
        try folder.write("Inbox/Friend.md", "![pic](attachments/pic.png)\n")
        await session.reload()
        try await session.lockNote("Inbox/Friend.md", sharedAttachments: .copy)
        try await session.locks.unlock(password: "pw")
        await session.reload()
        let trashed = try await session.moveToTrash("Inbox/Secret.md.n62lock")
        #expect(trashed.others.isEmpty)
        #expect(folder.exists("Inbox/attachments/pic.png.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aLockInTheMiddleOfASelectionWaitsAndALockedSessionRefusesTheRest() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        try folder.write("Inbox/Second.md", "Second note\n")
        await session.reload()
        try await session.lockNote("Inbox/Second.md")
        try await session.locks.unlock(password: "pw")
        await session.reload()
        // The idle timer fires while the first move is being done: the lock waits for it (the key is in use).
        let requests = LockRequests()
        let stop = session.observeMoves { _ in requests.results.append(session.lockNotes()) }
        let outcome = await session.moveItems(["Inbox/Secret.md.n62lock", "Inbox/Second.md.n62lock"], into: "Archive")
        stop()
        #expect(requests.results.first == false)
        #expect(outcome.done.count == 2 && outcome.failures.isEmpty)
        // Locked before the next selection: every item is refused with the offer to unlock, nothing moves.
        #expect(session.lockNotes())
        let refused = await session.moveItems(
            ["Archive/Secret.md.n62lock", "Archive/Second.md.n62lock"], into: "Inbox")
        #expect(refused.done.isEmpty && refused.failures.count == 2)
        #expect(refused.failures.allSatisfy { $0.needsUnlock })
        #expect(folder.exists("Archive/Secret.md.n62lock") && folder.exists("Archive/Second.md.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aSelectionOfLockedNotesGoesToTheTrash() async throws {
        let (folder, session) = try await fixture()
        defer { session.stop() }
        try folder.write("Inbox/Second.md", "Second note\n")
        await session.reload()
        try await session.lockNote("Inbox/Second.md")
        try await session.locks.unlock(password: "pw")
        await session.reload()
        let outcome = await session.moveItemsToTrash(["Inbox/Secret.md.n62lock", "Inbox/Second.md.n62lock"])
        #expect(outcome.failures.isEmpty && outcome.done.count == 2)
        // Two notes and the attachment of one of them: one step for the undo.
        #expect(session.lastTrashed?.itemCount == 3)
        try await session.restoreLastTrashed()
        #expect(folder.exists("Inbox/Secret.md.n62lock") && folder.exists("Inbox/Second.md.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func theUndoOfAMoveWithoutTextChangesNeedsTheUnlockedNotes() async throws {
        let (folder, session) = try await fixture()
        defer { session.stop() }
        try folder.write("Inbox/Plain.md", "No links at all.\n")
        await session.reload()
        try await session.lockNote("Inbox/Plain.md")
        try await session.locks.unlock(password: "pw")
        await session.reload()
        let preview = try await session.planRefactor(.move(path: "Inbox/Plain.md.n62lock", folder: "Archive"))
        try await session.applyRefactor(preview)
        #expect(session.lastRefactor != nil, "Nothing of the text is kept, the way back is offered")
        session.lockNotes()
        await #expect(throws: RefactorError.lockedNote) { try await session.undoLastRefactor() }
        #expect(folder.exists("Archive/Plain.md.n62lock"))
        try await session.locks.unlock(password: "pw")
        try await session.undoLastRefactor()
        #expect(folder.exists("Inbox/Plain.md.n62lock") && !folder.exists("Archive/Plain.md.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aLockBetweenThePlanAndTheApplyChangesNothing() async throws {
        let (folder, session) = try await fixture()
        defer { session.stop() }
        let preview = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Archive"))
        session.lockNotes()
        await #expect(throws: RefactorError.lockedNote) { try await session.applyRefactor(preview) }
        #expect(folder.exists("Inbox/Secret.md.n62lock") && !folder.exists("Archive/Secret.md.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func theModelDropsThePreviewThatReadLockedNotesWhenTheyLock() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let model = try #require(session.moveChooser(for: "Inbox/Secret.md.n62lock"))
        model.destinationFolder = "Archive/Deep"
        await model.submit()
        guard case .preview = model.phase else {
            Issue.record("expected a preview, got \(model.phase)")
            return
        }
        session.lockNotes()
        #expect(model.phase == .failed(.lockedNote))
    }

    @Test(.timeLimit(.minutes(1)))
    func aLockDuringThePlanDoesNotShowLockedText() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        // The lock comes while the plan waits (for the index).
        Task { @MainActor in session.lockNotes() }
        await #expect(throws: RefactorError.lockedNote) {
            _ = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Archive/Deep"))
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theItemIsHeldFromTheStartOfTheTrash() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let trashing = Task { @MainActor in try await session.moveToTrash("Inbox") }
        await Task.yield()
        // While the attachments are looked for, no window may begin to lock a note of the folder.
        #expect(session.isHeldByMove("Inbox/Secret.md.n62lock"))
        _ = try await trashing.value
        #expect(!session.isHeldByMove("Inbox/Secret.md.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func anAttachmentIsNotTrashedWhenTheVaultCannotBeReadAsAWhole() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        // A folder that cannot be listed may hold a note that links to the attachment.
        let hidden = folder.url.appendingPathComponent("Hidden")
        try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: hidden.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hidden.path) }
        let trashed = try await session.moveToTrash("Inbox/Secret.md.n62lock")
        #expect(trashed.others.isEmpty)
        #expect(folder.exists("Inbox/attachments/pic.png.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func anAttachmentThatUnsavedTextLinksToStaysWhenTheNoteIsTrashed() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        try folder.write("Friend.md", "# Friend\n")
        await session.reload()
        session.open("Friend.md")
        #expect(await eventually { session.openNote?.path == "Friend.md" })
        let note = try #require(session.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text += "![pic](Inbox/attachments/pic.png)\n"
        note.editor.userDidEdit()
        #expect(note.isDirty)
        let trashed = try await session.moveToTrash("Inbox/Secret.md.n62lock")
        // The link was written first, so the attachment has a user and stays.
        #expect(trashed.others.isEmpty)
        #expect(folder.exists("Inbox/attachments/pic.png.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func theLockWaitsForARefactorThatHoldsTheKey() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        session.items.lockedRefactorsRunning = 1
        #expect(!session.lockNotes())
        #expect(session.locks.currentSession != nil)
        session.items.lockedRefactorsRunning = 0
        #expect(session.lockNotes())
        #expect(session.locks.currentSession == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func theOutcomeLosesTheTextOfLockedNotesWhenTheyLock() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let model = try #require(session.moveChooser(for: "Inbox/Secret.md.n62lock"))
        model.destinationFolder = "Archive/Deep"
        await model.submit()
        await model.confirm()
        guard case .done(let outcome) = model.phase else {
            Issue.record("expected the change to be done, got \(model.phase)")
            return
        }
        #expect(outcome.receipt.holdsLockedText)
        session.lockNotes()
        guard case .done(let kept) = model.phase else {
            Issue.record("expected the change to stay done, got \(model.phase)")
            return
        }
        #expect(kept.receipt != outcome.receipt, "The text of the rewritten notes is gone from the receipt")
        #expect(kept.destination == outcome.destination)
    }

    @Test(.timeLimit(.minutes(1)))
    func theLockWaitsForTheTrashOfLockedNotes() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let trashing = Task { @MainActor in try await session.moveToTrash("Inbox/Secret.md.n62lock") }
        await Task.yield()
        // The scan of the attachments decrypts the note: the key stays until the note is in the trash.
        #expect(!session.lockNotes())
        #expect(session.locks.currentSession != nil)
        let trashed = try await trashing.value
        #expect(trashed.others.count == 1)
        #expect(session.lockNotes())
        #expect(session.locks.currentSession == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func theUndoOfAMoveOfAProtectedFolderNeedsTheUnlockedNotes() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        // A folder that holds only a protected attachment: no locked note to read or write in the plan.
        try folder.write("Tmp/plain.md", "# plain\n")
        try folder.writeBytes("Tmp/pic.png.n62lock", [1, 2, 3])
        await session.reload()
        let preview = try await session.planRefactor(.rename(path: "Tmp", name: "Tmp2"))
        try await session.applyRefactor(preview)
        #expect(session.lastRefactor != nil)
        session.lockNotes()
        await #expect(throws: RefactorError.lockedNote) { try await session.undoLastRefactor() }
        #expect(folder.exists("Tmp2/pic.png.n62lock"))
    }

    /// The vault of the fixture with a readable note that includes a protected `wrapper.puml`, which includes a protected
    /// `common.puml`, and a locked note that links `common.puml` (`cycle`: and `common.puml` includes the wrapper back).
    private func includeFixture(cycle: Bool = false) async throws -> (TempFolder, VaultSession) {
        let (folder, session) = try await fixture()
        let key = try session.locks.publicKey()
        func protect(_ path: String, _ text: String) throws {
            try folder.writeBytes(path, Array(try LockedFile.encrypt(Data(text.utf8), to: key)))
        }
        try folder.write("Inbox/Reader.md", "```plantuml\n@startuml\n!include attachments/wrapper.puml\n@enduml\n```\n")
        try protect("Inbox/attachments/wrapper.puml.n62lock", "@startuml\n!include common.puml\n@enduml\n")
        try protect(
            "Inbox/attachments/common.puml.n62lock",
            cycle ? "@startuml\n!include wrapper.puml\n@enduml\n" : "@startuml\n@enduml\n")
        try protect("Inbox/Diag.md.n62lock", "![c](attachments/common.puml)\n")
        await session.reload()
        return (folder, session)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aFileThatAProtectedDiagramIncludesStaysWhenTheNoteIsTrashed(cycle: Bool) async throws {
        let (folder, session) = try await includeFixture(cycle: cycle)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let trashed = try await session.moveToTrash("Inbox/Diag.md.n62lock")
        // The readable note includes the wrapper, which includes the file: it has users, so it stays.
        #expect(trashed.others.isEmpty)
        #expect(folder.exists("Inbox/attachments/common.puml.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func aFileThatAProtectedDiagramIncludesStaysWhenTheNoteMoves(cycle: Bool) async throws {
        let (folder, session) = try await includeFixture(cycle: cycle)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let preview = try await session.planRefactor(.move(path: "Inbox/Diag.md.n62lock", folder: "Archive"))
        #expect(preview.plan.moves.map(\.to) == ["Archive/Diag.md.n62lock"])
        #expect(preview.plan.warnings.contains { $0.kind == .attachmentNotMoved })
    }

    @Test func theEvidenceOfAConversationFollowsAMovedLockedNote() {
        var evidence = ConversationEvidence()
        evidence.add("Inbox/Secret.md")
        evidence.follow([(from: "Inbox/Secret.md.n62lock", to: "Archive/Hidden.md.n62lock")])
        #expect(evidence.paths == ["Archive/Hidden.md"])
        evidence.follow([(from: "Archive", to: "Done")])
        #expect(evidence.paths == ["Done/Hidden.md"])
    }
}

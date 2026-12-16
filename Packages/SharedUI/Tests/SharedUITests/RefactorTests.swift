import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct RefactorTests {
    private func vaultFolder() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Inbox.md", "# Inbox\n\nSee [[Garden]] and [[Garden#Plan|plan]] and [x](Garden.md).\n")
        try folder.write("Garden.md", "# Garden\n\n## Plan\n\nBack to [[Inbox]].\n")
        try folder.write("Work/Todo.md", "Todo [[Garden]]\n")
        try folder.write("Secret.md.n62lock", "locked bytes")
        return folder
    }

    private func read(_ folder: TempFolder, _ path: String) throws -> String {
        try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
    }

    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeIndexedSession(folder)
        #expect(session.indexState == .ready)
        return session
    }

    @Test func anOldPreviewCannotMoveAFolderThatGotAProtectedAttachmentMeanwhile() async throws {
        let folder = try TempFolder()
        try folder.write("Docs/Note.md", "# Note\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let preview = try await session.planRefactor(.rename(path: "Docs", name: "Papers"))
        // Synchronization brings a protected attachment while the confirmation is open (the tree does not know yet).
        try folder.writeBytes("Docs/pic.png.n62lock", [1, 2, 3])
        await #expect(throws: RefactorError.protectedAttachment) { try await session.applyRefactor(preview) }
        #expect(folder.exists("Docs/Note.md") && !folder.exists("Papers"))
    }

    @Test func aNoteCannotTakeTheNameOfALockedNote() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        await #expect(throws: RefactorError.refactor(.destinationExists("Secret.md"))) {
            _ = try await session.planRefactor(.rename(path: "Garden.md", name: "Secret"))
        }
        // The locked note is not in the tree yet: the disk tells.
        try folder.write("Work/Garden.md.n62lock", "locked")
        await #expect(throws: RefactorError.refactor(.destinationExists("Work/Garden.md"))) {
            _ = try await session.planRefactor(.move(path: "Garden.md", folder: "Work"))
        }
    }

    /// The preview serves a plain file before the protected twin, so an attachment that takes the plain name of a
    /// protected one would show its image in the notes of the protected one.
    @Test func anAttachmentCannotTakeThePlainNameOfAProtectedAttachment() async throws {
        let folder = try vaultFolder()
        try folder.write("attachments/pic.png.n62lock", "locked image")
        try folder.write("attachments/other.png", "other image")
        try folder.write("Other/other.png", "another image")
        try folder.write("Work/other.png.n62lock", "locked too")
        let session = try await session(folder)
        defer { session.stop() }
        await #expect(throws: RefactorError.refactor(.destinationExists("attachments/pic.png"))) {
            _ = try await session.planRefactor(.rename(path: "attachments/other.png", name: "pic.png"))
        }
        await #expect(throws: RefactorError.refactor(.destinationExists("Work/other.png"))) {
            _ = try await session.planRefactor(.move(path: "Other/other.png", folder: "Work"))
        }
        // Another name is fine.
        _ = try await session.planRefactor(.rename(path: "attachments/other.png", name: "third.png"))
    }

    /// A note that is being encrypted is replaced by its locked file: a rewrite of its links now would be lost.
    @Test func aRenameThatRewritesANoteThatIsBeingLockedIsRefused() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let preview = try await session.planRefactor(.rename(path: "Garden.md", name: "Orchard"))
        #expect(preview.changedNoteCount == 2)
        session.pathsBeingLocked.insert("Work/Todo.md")
        await #expect(throws: RefactorError.noteBeingLocked) { _ = try await session.applyRefactor(preview) }
        let todo = try read(folder, "Work/Todo.md")
        #expect(todo == "Todo [[Garden]]\n")
        #expect(folder.exists("Garden.md"))
        // The note that is renamed or moved itself, or the folder around it, counts too.
        session.pathsBeingLocked = ["Garden.md"]
        await #expect(throws: RefactorError.noteBeingLocked) {
            _ = try await session.planRefactor(.rename(path: "Garden.md", name: "Orchard"))
        }
        session.pathsBeingLocked = ["Work/Todo.md"]
        await #expect(throws: RefactorError.noteBeingLocked) {
            _ = try await session.planRefactor(.rename(path: "Work", name: "Job"))
        }
    }

    @Test func renamingShowsWhatChangesAndFixesTheLinks() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let model = try #require(session.renameModel(for: "Garden.md"))
        #expect(model.name == "Garden")
        #expect(!model.canSubmit)
        model.name = "Orchard"
        #expect(model.canSubmit)
        await model.submit()
        guard case .preview(let preview) = model.phase else {
            Issue.record("expected a preview, got \(model.phase)")
            return
        }
        #expect(preview.changedNoteCount == 2)
        #expect(preview.rewrittenLinkCount == 4)
        #expect(preview.lockedNoteCount == 1)
        #expect(preview.destination == "Orchard.md")
        // Nothing is written before the confirmation.
        #expect(folder.exists("Garden.md"))
        #expect(try read(folder, "Inbox.md").contains("[[Garden]]"))

        await model.confirm()
        guard case .done(let outcome) = model.phase else {
            Issue.record("expected done, got \(model.phase)")
            return
        }
        #expect(outcome.rewrittenLinkCount == 4)
        #expect(!folder.exists("Garden.md"))
        #expect(
            try read(folder, "Inbox.md")
                == "# Inbox\n\nSee [[Orchard]] and [[Orchard#Plan|plan]] and [x](Orchard.md).\n")
        #expect(try read(folder, "Work/Todo.md") == "Todo [[Orchard]]\n")
        #expect(session.lastRefactor == outcome)
        #expect(session.root.item(at: "Orchard.md") != nil)
        #expect(session.root.item(at: "Garden.md") == nil)
    }

    @Test func aRenameThatTouchesNothingElseIsDoneAtOnce() async throws {
        let folder = try TempFolder()
        try folder.write("Lonely.md", "# Lonely\n")
        let session = try await session(folder)
        defer { session.stop() }
        let model = try #require(session.renameModel(for: "Lonely.md"))
        model.name = "Alone"
        await model.submit()
        guard case .done = model.phase else {
            Issue.record("expected done, got \(model.phase)")
            return
        }
        #expect(folder.exists("Alone.md"))
    }

    @Test func undoTakesTheWholeRenameBack() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let original = try read(folder, "Inbox.md")
        let model = try #require(session.renameModel(for: "Garden.md"))
        model.name = "Orchard"
        await model.submit()
        await model.confirm()
        try await session.undoLastRefactor()
        #expect(folder.exists("Garden.md"))
        #expect(!folder.exists("Orchard.md"))
        #expect(try read(folder, "Inbox.md") == original)
        #expect(session.lastRefactor == nil)
        #expect(session.root.item(at: "Garden.md") != nil)
    }

    @Test func movingANoteIntoAFolderFixesItsRelativeLinks() async throws {
        let folder = try vaultFolder()
        try folder.write("Work/Plan.md", "Plan [Back](../Inbox.md)\n")
        let session = try await session(folder)
        defer { session.stop() }
        let model = try #require(session.moveModel(for: "Work/Plan.md", into: ""))
        await model.submit()
        await model.confirm()
        guard case .done = model.phase else {
            Issue.record("expected done, got \(model.phase)")
            return
        }
        #expect(folder.exists("Plan.md"))
        #expect(try read(folder, "Plan.md") == "Plan [Back](Inbox.md)\n")
    }

    @Test func movingAFolderMovesTheTabsAndTheSelectionWithIt() async throws {
        let folder = try vaultFolder()
        try folder.write("Archive/keep.md", "keep\n")
        let session = try await session(folder)
        defer { session.stop() }
        session.open("Work/Todo.md")
        #expect(await eventually { session.openNote?.path == "Work/Todo.md" })
        let model = try #require(session.moveModel(for: "Work", into: "Archive"))
        await model.submit()
        await model.confirm()
        #expect(folder.exists("Archive/Work/Todo.md"))
        #expect(await eventually { session.openNote?.path == "Archive/Work/Todo.md" })
        #expect(session.openNotePath == "Archive/Work/Todo.md")
        #expect(session.activeTab?.path == "Archive/Work/Todo.md")
        #expect(session.selection == "Archive/Work/Todo.md")
        #expect(session.recentPaths.first == "Archive/Work/Todo.md")
    }

    @Test func unsavedChangesOfTheOpenNoteAreSavedBeforeTheRename() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        session.open("Inbox.md")
        #expect(await eventually { session.openNote?.path == "Inbox.md" })
        let note = try #require(session.openNote)
        let buffer = RecordingBuffer()
        note.editor.attach(buffer)
        buffer.text += "Typed [[Garden]]\n"
        note.editor.userDidEdit()
        #expect(note.isDirty)
        let model = try #require(session.renameModel(for: "Garden.md"))
        model.name = "Orchard"
        await model.submit()
        await model.confirm()
        // The typed link was written first, so the rename fixed it too.
        #expect(try read(folder, "Inbox.md").contains("Typed [[Orchard]]"))
    }

    @Test func lockedNotesWaitForTheUnlockingBeforeTheyAreRenamedOrMoved() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(session.needsUnlock(toChange: "Secret.md.n62lock"))
        await #expect(throws: RefactorError.lockedNote) {
            _ = try await session.planRefactor(.rename(path: "Secret.md.n62lock", name: "Other"))
        }
        await #expect(throws: RefactorError.lockedNote) {
            _ = try await session.planRefactor(.move(path: "Secret.md.n62lock", folder: "Work"))
        }
    }

    @Test func aNameThatIsTakenIsReported() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer { session.stop() }
        let model = try #require(session.renameModel(for: "Garden.md"))
        model.name = "Inbox"
        await model.submit()
        #expect(model.phase == .failed(.refactor(.destinationExists("Inbox.md"))))
        model.back()
        #expect(model.phase == .input)
    }

    @Test func aNameWithNothingUsableIsRefused() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let model = try #require(session.renameModel(for: "Garden.md"))
        model.name = "#^[]"
        await model.submit()
        #expect(model.phase == .failed(.invalidName))
    }

    @Test func movingIntoTheSameFolderOrIntoItselfIsNotOffered() async throws {
        let folder = try vaultFolder()
        let session = try await session(folder)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        #expect(session.moveModel(for: "Work/Todo.md", into: "Work") == nil)
        #expect(session.moveModel(for: "Work", into: "Work/Sub") == nil)
    }

    @Test func withoutAnIndexNothingIsPlanned() async throws {
        let folder = try vaultFolder()
        let session = try await makeSession(folder)
        defer { session.stop() }
        let model = try #require(session.renameModel(for: "Garden.md"))
        model.name = "Orchard"
        await model.submit()
        #expect(model.phase == .failed(.indexUnavailable))
    }

    @Test func foldersAreListedForTheChoiceOfADestination() async throws {
        let folder = try vaultFolder()
        try folder.write("Work/Sub/x.md", "x\n")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.allFolders == ["Work", "Work/Sub"])
    }

    @Test func notesKeepTheirExtensionWhenRenamed() throws {
        let note = TreeItem(id: "a.md", name: "a.md", kind: .note)
        #expect(try VaultSession.itemName("New name", like: note) == "New name.md")
        #expect(try VaultSession.itemName("New.md", like: note) == "New.md")
        let file = TreeItem(id: "p.png", name: "p.png", kind: .attachment)
        #expect(try VaultSession.itemName("q.png", like: file) == "q.png")
        #expect(throws: RefactorError.invalidName) { try VaultSession.itemName("  ", like: note) }
    }
}

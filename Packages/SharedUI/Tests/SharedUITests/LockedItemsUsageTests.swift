import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Every way a note can link `attachments/pic.png` that the protection of attachments knows (raw HTML `<img src>` is
/// not one of them: the app does not take it for a link to a file of the vault).
let attachmentLinkKinds: [String] = [
    "![a](attachments/pic.png)\n",
    "![shared](\nattachments/pic.png)\n",
    "![shared][p]\n\n[p]: attachments/pic.png\n",
    "![[pic.png]]\n",
    "[[attachments/pic.png]]\n",
    "[file](attachments/pic.png)\n",
]

/// Who uses an attachment is read with the one complete reading of links (docs/16): every kind of link of another note,
/// readable or locked, keeps the attachment of a moved or trashed locked note where it is.
extension LockedItemsRefactorTests {
    /// `fixture()`: the locked `Inbox/Secret.md` links `pic.png`; `other` is another note of the folder that links it too.
    private func usageFixture(other: String, locked: Bool) async throws -> (TempFolder, VaultSession) {
        let (folder, session) = try await fixture()
        if locked {
            let key = try session.locks.publicKey()
            try folder.writeBytes("Inbox/Other.md.n62lock", Array(try LockedFile.encrypt(Data(other.utf8), to: key)))
        } else {
            try folder.write("Inbox/Other.md", other)
        }
        await session.reload()
        return (folder, session)
    }

    @Test(.timeLimit(.minutes(1)), arguments: attachmentLinkKinds, [false, true])
    func anyKindOfLinkOfAnotherNoteKeepsTheAttachmentWhenTheNoteMoves(link: String, locked: Bool) async throws {
        let (folder, session) = try await usageFixture(other: link, locked: locked)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let preview = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Archive"))
        #expect(preview.plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"], "\(link)")
    }

    @Test(.timeLimit(.minutes(1)), arguments: attachmentLinkKinds, [false, true])
    func anyKindOfLinkOfAnotherNoteKeepsTheAttachmentWhenTheNoteIsTrashed(link: String, locked: Bool) async throws {
        let (folder, session) = try await usageFixture(other: link, locked: locked)
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let trashed = try await session.moveToTrash("Inbox/Secret.md.n62lock")
        #expect(trashed.others.isEmpty, "\(link)")
        #expect(folder.exists("Inbox/attachments/pic.png.n62lock"))
    }
    /// A second window of the vault with `Friend.md` open and a link to the attachment typed in it, not saved.
    private func windowWithUnsavedLink(_ folder: TempFolder) async throws -> (VaultSession, FakeBuffer) {
        try folder.write("Friend.md", "# Friend\n")
        let other = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        other.open("Friend.md")
        #expect(await eventually { other.openNote?.path == "Friend.md" })
        let note = try #require(other.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("![p](Inbox/attachments/pic.png)\n", in: note)
        #expect(note.isDirty)
        // The editor keeps its buffer weakly: the caller holds it as long as the window is typed in.
        return (other, buffer)
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnsavedLinkInAnotherWindowKeepsTheAttachmentWhenTheNoteMoves() async throws {
        let (folder, session) = try await fixture()
        let (other, buffer) = try await windowWithUnsavedLink(folder)
        defer {
            withExtendedLifetime(buffer) {}
            other.stop()
            session.stop()
            withExtendedLifetime(folder) {}
        }
        await session.reload()
        #expect(session.siblingSessions().count == 1)
        let preview = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Archive"))
        // What was typed there is written first, so the attachment has a user.
        #expect(preview.plan.moves.map(\.to) == ["Archive/Secret.md.n62lock"])
        #expect(
            try String(contentsOf: folder.url.appendingPathComponent("Friend.md"), encoding: .utf8).contains("pic.png"))
    }

    @Test(.timeLimit(.minutes(1)))
    func textThatCannotBeSavedInAnotherWindowRefusesThePlan() async throws {
        let (folder, session) = try await fixture()
        let (other, buffer) = try await windowWithUnsavedLink(folder)
        defer {
            withExtendedLifetime(buffer) {}
            other.stop()
            session.stop()
            withExtendedLifetime(folder) {}
        }
        // The file changed elsewhere: the typed text cannot be written (a conflict), so nothing may be assumed.
        try folder.write("Friend.md", "# Changed elsewhere, and longer than before\n")
        await session.reload()
        // What is typed there cannot be written: nothing is planned on the files as they are.
        await #expect(throws: RefactorError.unsavedConflict) {
            _ = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Archive"))
        }
        #expect(folder.exists("Inbox/Secret.md.n62lock"))
    }
    @Test(.timeLimit(.minutes(1)))
    func aPlanIsStaleWhenAnotherNoteChangedSinceItDecidedOnTheAttachments() async throws {
        let (folder, session) = try await fixture()
        defer {
            session.stop()
            withExtendedLifetime(folder) {}
        }
        let preview = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Archive"))
        #expect(preview.plan.moves.contains { $0.reason == .exclusiveAttachment })
        // The preview is open; a synchronization brings a note that links the attachment.
        try folder.write("Brought.md", "![b](Inbox/attachments/pic.png)\n")
        await #expect(throws: RefactorError.refactor(.planChanged(""))) { try await session.applyRefactor(preview) }
        #expect(folder.exists("Inbox/Secret.md.n62lock") && folder.exists("Inbox/attachments/pic.png.n62lock"))
    }
    @Test(.timeLimit(.minutes(1)))
    func anUnsavedLinkTypedInAnotherWindowAfterThePreviewMakesThePlanStale() async throws {
        let (folder, session) = try await fixture()
        // The note exists when the plan is made: only its text changes (no new file to give the change away).
        try folder.write("Friend.md", "# Friend\n")
        await session.reload()
        let preview = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Archive"))
        #expect(preview.plan.moves.contains { $0.reason == .exclusiveAttachment })
        // After the preview another window gets a link to the attachment typed, not saved.
        let (other, buffer) = try await windowWithUnsavedLink(folder)
        defer {
            withExtendedLifetime(buffer) {}
            other.stop()
            session.stop()
            withExtendedLifetime(folder) {}
        }
        // The apply writes it first, and the check of what the plan stood on sees the new link.
        await #expect(throws: RefactorError.refactor(.planChanged("Friend.md"))) {
            try await session.applyRefactor(preview)
        }
        #expect(folder.exists("Inbox/attachments/pic.png.n62lock") && folder.exists("Inbox/Secret.md.n62lock"))
    }

    @Test(.timeLimit(.minutes(1)))
    func textThatCannotBeSavedAfterThePreviewRefusesTheApply() async throws {
        let (folder, session) = try await fixture()
        let preview = try await session.planRefactor(.move(path: "Inbox/Secret.md.n62lock", folder: "Archive"))
        let (other, buffer) = try await windowWithUnsavedLink(folder)
        defer {
            withExtendedLifetime(buffer) {}
            other.stop()
            session.stop()
            withExtendedLifetime(folder) {}
        }
        try folder.write("Friend.md", "# Changed elsewhere, and longer than before\n")
        await #expect(throws: RefactorError.unsavedConflict) { try await session.applyRefactor(preview) }
        #expect(folder.exists("Inbox/Secret.md.n62lock") && !folder.exists("Archive/Secret.md.n62lock"))
    }
}

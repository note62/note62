import EditorKit
import Foundation
import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Inserting what was picked, pasted or dropped on iOS: the note is chosen first, the file arrives later.
@MainActor @Suite struct AttachmentInsertTests {
    private static let moment: Date = {
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute) = (2026, 12, 10, 15, 30)
        return Calendar.gregorianLocal.date(from: parts) ?? Date()
    }()

    private static let png = AttachmentSource.image(Data([1]), fileExtension: "png")

    private func opened(_ folder: TempFolder, _ path: String = "Plan.md") async throws -> VaultSession {
        try folder.write("Plan.md", "# Plan\n\ntail\n")
        try folder.write("Other.md", "# Other\n")
        let session = try await makeSession(folder)
        session.now = { Self.moment }
        session.select(path)
        _ = await eventually { session.openNote?.path == path }
        return session
    }

    @Test func theLinkGoesToTheCaretAsItIsWhenTheFileArrives() async throws {
        let folder = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        let target = try #require(session.attachmentTarget())
        let editor = try #require(session.openNote?.editor)
        // The caret moved while the file was loading: the buffer of the editor says where it is now.
        let buffer = CaretStringBuffer()
        editor.attach(buffer)
        buffer.selection = NSRange(location: (buffer.text as NSString).range(of: "tail").location, length: 0)
        #expect(session.insertAttachments([Self.png], into: target))
        #expect(buffer.text.contains("![[Plan-2026-12-10-1530.png]]tail"))
        #expect(buffer.commands == 1)  // one step of undo
        #expect(folder.exists("attachments/Plan-2026-12-10-1530.png"))
    }

    @Test func withoutAViewTheLinkStillGoesIntoTheText() async throws {
        let folder = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        let editor = try #require(session.openNote?.editor)
        #expect(session.insertAttachments([Self.png], into: "Plan.md"))
        #expect(editor.text.contains("![[Plan-2026-12-10-1530.png]]"))
        #expect(editor.isDirty)
    }

    @Test func severalFilesGoInOneLinkPerLineAndNamesDoNotCollide() async throws {
        let folder = try TempFolder()
        let outside = try TempFolder()
        try outside.write("a.pdf", "a")
        try outside.write("c.zip", "c")
        let session = try await opened(folder)
        defer { session.stop() }
        let editor = try #require(session.openNote?.editor)
        let files = ["a.pdf", "c.zip"].map { AttachmentSource.file(outside.url.appendingPathComponent($0)) }
        #expect(session.insertAttachments(files, into: "Plan.md", mode: .embed))
        #expect(editor.text.contains("![[a-2026-12-10-1530.pdf]]\n[[c-2026-12-10-1530.zip]]"))
        #expect(session.insertAttachments([Self.png, Self.png], into: "Plan.md"))
        #expect(editor.text.contains("![[Plan-2026-12-10-1530.png]]\n![[Plan-2026-12-10-1530-2.png]]"))
    }

    @Test func nothingIsStoredWhenTheNoteWasClosedMeanwhile() async throws {
        let folder = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        let target = try #require(session.attachmentTarget())
        session.select("Other.md")
        _ = await eventually { session.openNote?.path == "Other.md" }
        #expect(!session.insertAttachments([Self.png], into: target))
        #expect(session.attachmentFailure != nil)
        #expect(!folder.exists("attachments"))
        #expect(session.openNote?.editor.text.contains("![[") == false)
    }

    @Test func aCaptureOfAClosedNoteBecomesANewNoteOfTheInbox() async throws {
        let folder = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        session.select("Other.md")
        _ = await eventually { session.openNote?.path == "Other.md" }
        await session.insertCapture(Data([1]), fileExtension: "jpg", into: "Plan.md", title: "Photo")
        let path = try #require(session.capturedElsewhere)
        #expect(path.hasSuffix("Photo.md"))
        let text = try String(contentsOf: folder.url.appendingPathComponent(path), encoding: .utf8)
        #expect(text.contains("![[Photo-2026-12-10-1530.jpg]]"))
        #expect(session.attachmentFailure == nil)
        // Neither the closed note nor the open one was written into.
        let plan = try String(contentsOf: folder.url.appendingPathComponent("Plan.md"), encoding: .utf8)
        #expect(plan == "# Plan\n\ntail\n")
        #expect(session.openNote?.editor.isDirty == false)
    }

    @Test func aCaptureOfTheOpenNoteGoesIntoIt() async throws {
        let folder = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        await session.insertCapture(Data([1]), fileExtension: "pdf", into: "Plan.md", title: "Scan")
        #expect(session.openNote?.editor.text.contains("![[Plan-2026-12-10-1530.pdf]]") == true)
        #expect(session.capturedElsewhere == nil)
    }

    @Test func aCaptureOfANoteProtectedMeanwhileLeavesNoPlainCopy() async throws {
        let folder = try TempFolder()
        try folder.write("Private/Secret.md", "# Secret\n")
        let session = try await opened(folder, "Private/Secret.md")
        defer { session.stop() }
        session.select("Other.md")
        _ = await eventually { session.openNote?.path == "Other.md" }
        try LockedFolderStorage(vaultRoot: folder.url).mark("Private")
        await session.insertCapture(Data([1]), fileExtension: "jpg", into: "Private/Secret.md", title: "Photo")
        #expect(session.capturedElsewhere == nil)
        #expect(session.attachmentFailure != nil)
        #expect(!folder.exists("Private/attachments"))
        #expect(!folder.exists("Inbox"))
    }

    @Test func nothingIsWrittenIntoAClosedVault() async throws {
        let folder = try TempFolder()
        let session = try await opened(folder)
        session.stop()
        #expect(!session.insertAttachments([Self.png], into: "Plan.md"))
        await session.insertCapture(Data([1]), fileExtension: "jpg", into: "Plan.md", title: "Photo")
        #expect(!folder.exists("attachments"))
        #expect(!folder.exists("Inbox"))
    }

    @Test func aFailedWriteSaysSoAndInsertsNothing() async throws {
        let folder = try TempFolder()
        // A file where the folder of attachments would be: nothing can be written into it.
        try folder.write("attachments", "not a folder")
        let session = try await opened(folder)
        defer { session.stop() }
        #expect(!session.insertAttachments([Self.png], into: "Plan.md"))
        #expect(session.attachmentFailure != nil)
        #expect(session.openNote?.editor.text.contains("![[") == false)
    }

    @Test func aNoteInAProtectedFolderTakesNoAttachmentAndNoPlainCopyStays() async throws {
        let folder = try TempFolder()
        try folder.write("Private/Secret.md", "# Secret\n")
        let session = try await opened(folder, "Private/Secret.md")
        defer { session.stop() }
        try LockedFolderStorage(vaultRoot: folder.url).mark("Private")
        #expect(session.attachmentTarget() == nil)
        #expect(session.attachmentFailure != nil)
        session.attachmentFailure = nil
        #expect(!session.insertAttachments([Self.png], into: "Private/Secret.md"))
        #expect(session.attachmentFailure != nil)
        #expect(!folder.exists("Private/attachments"))
    }

    @Test func aProtectedNoteSaysWhyAPasteDoesNothing() async throws {
        let folder = try TempFolder()
        try folder.write("Private/Secret.md", "# Secret\n")
        let session = try await opened(folder, "Private/Secret.md")
        defer { session.stop() }
        try LockedFolderStorage(vaultRoot: folder.url).mark("Private")
        let note = try #require(session.openNote)
        var asked = 0
        session.connectAttachmentRefusal(of: note) { asked += 1 }
        note.editor.attachmentItemHandler?([NSItemProvider()], false)
        #expect(session.attachmentFailure != nil)
        note.editor.requestAttachmentPicker()
        #expect(asked == 1)
        #expect(note.editor.hasAttachmentPicker?() == false)  // no "Attachment…" in the slash menu, as on the Mac
    }

    @Test func aScanIsOnePDFNamedAfterTheNote() async throws {
        let folder = try TempFolder()
        let session = try await opened(folder)
        defer { session.stop() }
        #expect(await VaultSession.scannedAttachment(pages: [Data("no image".utf8)]) == nil)
        #expect(session.insertAttachments([.image(Data([2]), fileExtension: "pdf")], into: "Plan.md"))
        #expect(folder.exists("attachments/Plan-2026-12-10-1530.pdf"))
    }
}

/// A view of the editor that is only a string with a caret.
@MainActor
private final class CaretStringBuffer: EditorBuffer {
    var text = ""
    var selection = NSRange(location: 0, length: 0)
    var commands = 0

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }
    func load(_ text: String) { self.text = text }
    func currentSelection() -> NSRange? { selection }
    func applyCommand(_ edit: TextEdit) {
        commands += 1
        replace(edit.range, with: edit.replacement)
        selection = edit.selection
    }
}

import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Pictures and files added to an open protected note on the iPhone and the iPad (#1393).
@MainActor
@Suite struct ProtectedNoteInsertTests {
    private static let locked = "Secret.md.n62lock"
    private static let png = AttachmentSource.image(Data(imageBytes()), fileExtension: "png")

    private func start() async throws -> (TempFolder, VaultSession) {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        session.open(Self.locked)
        #expect(await eventually { session.openNote?.path == Self.locked })
        return (folder, session)
    }

    @Test func theOpenProtectedNoteTakesAPictureWhichIsEncrypted() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }

        #expect(session.attachmentTarget() == Self.locked)
        #expect(session.insertAttachments([Self.png], into: Self.locked))

        #expect(session.openNote?.editor.text.contains("![[Secret-") == true)
        #expect(session.attachmentFailure == nil)
        let stored = try FileManager.default.contentsOfDirectory(
            atPath: folder.url.appendingPathComponent("attachments").path)
        #expect(stored.count == 1)
        #expect(stored.first?.hasSuffix(".png.n62lock") == true)
        #expect(filesContaining(marker, below: folder.url).isEmpty)
    }

    @Test func aCaptureWhoseNoteWasLockedMeanwhileWritesNothing() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        session.lockNotes()
        #expect(await eventually { session.openNote == nil })

        await session.insertCapture(Data(imageBytes()), fileExtension: "jpg", into: Self.locked, title: "Photo")

        #expect(session.attachmentFailure != nil)
        #expect(session.capturedElsewhere == nil)
        #expect(!folder.exists("attachments") && !folder.exists("Inbox"))
        #expect(filesContaining(marker, below: folder.url).isEmpty)
    }

    /// The bar above the keyboard and the slash menu offer it; the command of the Mac does not change.
    @Test func thePickerOfTheiPhoneIsConnectedForAProtectedNote() async throws {
        let (_, session) = try await start()
        defer { session.stop() }
        let note = try #require(session.openNote)
        var asked = 0

        session.connectPickedAttachments(of: note) { asked += 1 }
        note.editor.requestAttachmentPicker()

        #expect(asked == 1)
        #expect(note.editor.hasAttachmentPicker?() == true)
        #expect(session.canPickAttachment)
        #expect(!session.canInsertAttachment)
    }

    @Test func aFileForAProtectedNoteIsReadIntoMemory() throws {
        let folder = try TempFolder()
        try folder.writeBytes("Invoice 7.pdf", imageBytes("pdf"))

        let read = PickedFile.inMemory(folder.url.appendingPathComponent("Invoice 7.pdf"))

        #expect(read == .source(.named(Data(imageBytes("pdf")), base: "Invoice 7", fileExtension: "pdf")))
    }

    @Test func aFileOverTheLimitIsRefusedBeforeItIsRead() throws {
        let folder = try TempFolder()
        try folder.writeBytes("big.bin", [1])
        let url = folder.url.appendingPathComponent("big.bin")
        // Sparse: the size is what counts, nothing of it is written or read.
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(LockedAttachment.maximumPlainSize) + 1)
        try handle.close()

        #expect(PickedFile.inMemory(url) == .tooLarge)
        #expect(PickedFile.inMemory(folder.url) == .unreadable)
    }
}

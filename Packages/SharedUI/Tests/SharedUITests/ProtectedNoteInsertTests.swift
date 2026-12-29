import Foundation
@_spi(Testing) import LockKit
import Testing
import UniformTypeIdentifiers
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

    @Test func aCaptureWhoseNoteWasLockedMeanwhileIsKeptInANewProtectedNote() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        session.lockNotes()
        #expect(await eventually { session.openNote == nil })

        await session.insertCapture(Data(imageBytes()), fileExtension: "jpg", into: Self.locked, title: "Photo")

        #expect(session.attachmentFailure == nil)
        #expect(session.capturedElsewhere == "Secret – Photo.md.n62lock")
        #expect(filesContaining(marker, below: folder.url).isEmpty)
        #expect(!folder.exists("Secret – Photo.md") && !folder.exists("Inbox"))
        try await session.locks.unlock(password: "pw")
        let text = try plainText(of: "Secret – Photo.md.n62lock", in: folder, session)
        #expect(text.contains("![[Secret-"))
        let stored = try attachments(folder)
        #expect(stored.count == 1 && stored.first?.hasSuffix(".jpg.n62lock") == true)
        #expect(session.root.item(at: "Secret – Photo.md.n62lock") != nil)
    }

    @Test func aSecondCaptureGetsItsOwnNote() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        session.lockNotes()
        #expect(await eventually { session.openNote == nil })

        await session.insertCapture(Data(imageBytes("1")), fileExtension: "jpg", into: Self.locked, title: "Photo")
        await session.insertCapture(Data(imageBytes("2")), fileExtension: "jpg", into: Self.locked, title: "Photo")

        #expect(session.capturedElsewhere == "Secret – Photo-2.md.n62lock")
        #expect(folder.exists("Secret – Photo.md.n62lock"))
        #expect(try attachments(folder).count == 2)
    }

    /// Asked with the names as they are on the disk: a disk that tells the case apart has the note under its own
    /// spelling only.
    @Test func theNameOfTheNewNoteCountsWhatIsThereInAnyCase() {
        let there = ["Secret – Photo.md.n62lock", "secret – photo-2.md", "Other.md"]

        #expect(VaultSession.freeNoteName(stem: "Secret – Photo", taken: there) == "Secret – Photo-3.md")
        #expect(VaultSession.freeNoteName(stem: "Secret – Scan", taken: there) == "Secret – Scan.md")
    }

    /// The note was readable when the camera was opened and protected when the picture was ready.
    @Test func aCaptureOfANoteProtectedMeanwhileIsEncrypted() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        try await session.lockNote("Public.md")

        await session.insertCapture(Data(imageBytes()), fileExtension: "jpg", into: "Public.md", title: "Photo")

        #expect(session.capturedElsewhere == "Public – Photo.md.n62lock")
        #expect(filesContaining(marker, below: folder.url).isEmpty)
        #expect(try attachments(folder).allSatisfy { $0.hasSuffix(".n62lock") })
    }

    @Test func withoutTheKeyACaptureWritesNothing() async throws {
        let folder = try lockNotesFolder()
        try folder.write("Gone.md.n62lock", "N62LOCK 1\nx")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }

        await session.insertCapture(Data(imageBytes()), fileExtension: "jpg", into: "Gone.md.n62lock", title: "Photo")

        #expect(session.attachmentFailure != nil)
        #expect(session.capturedElsewhere == nil)
        #expect(!folder.exists("attachments") && !folder.exists("Gone – Photo.md.n62lock"))
        #expect(filesContaining(marker, below: folder.url).isEmpty)
    }

    private func attachments(_ folder: TempFolder) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("attachments").path)
    }

    private func plainText(of path: String, in folder: TempFolder, _ session: VaultSession) throws -> String {
        let key = try #require(session.locks.currentSession)
        return try #require(String(bytes: try key.decrypt(try fileBytes(folder, path)), encoding: .utf8))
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

    /// A pasted or dropped file has no size on its provider: it is read through a file, which has one.
    @Test func aFileOfAnItemProviderIsBoundedToo() async throws {
        let folder = try TempFolder()
        try folder.writeBytes("small.pdf", imageBytes("drop"))
        try folder.writeBytes("big.pdf", [1])
        let big = folder.url.appendingPathComponent("big.pdf")
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(LockedAttachment.maximumPlainSize) + 1)
        try handle.close()
        let small = try #require(NSItemProvider(contentsOf: folder.url.appendingPathComponent("small.pdf")))
        let large = try #require(NSItemProvider(contentsOf: big))

        let read = await PickedFile.inMemory(small, type: .pdf, fallbackName: "File")

        #expect(read == .source(.named(Data(imageBytes("drop")), base: "File", fileExtension: "pdf")))
        #expect(await PickedFile.inMemory(large, type: .pdf, fallbackName: "File") == .tooLarge)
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

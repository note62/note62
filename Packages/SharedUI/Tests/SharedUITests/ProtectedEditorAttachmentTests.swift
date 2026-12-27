import EditorKit
import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Paste, drop and "Attachment…" of the Mac in an open protected note (#1393).
@MainActor
@Suite struct ProtectedEditorAttachmentTests {
    private static let locked = "Secret.md.n62lock"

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

    private func stored(_ folder: TempFolder) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("attachments").path))
            ?? []
    }

    @Test func aPastedPictureAndADroppedFileAreEncrypted() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let outside = try TempFolder()
        try outside.writeBytes("Invoice.pdf", imageBytes("pdf"))
        let editor = try #require(session.openNote?.editor)

        let pasted = editor.attachmentProvider?(.image(Data(imageBytes()), fileExtension: "png"))
        let dropped = editor.attachmentProvider?(.files([outside.url.appendingPathComponent("Invoice.pdf")]))

        #expect(pasted?.contains("![[Secret-") == true)
        #expect(dropped?.contains("Invoice") == true)
        #expect(stored(folder).count == 2 && stored(folder).allSatisfy { $0.hasSuffix(".n62lock") })
        #expect(filesContaining(marker, below: folder.url).isEmpty)
        #expect(session.canInsertAttachment)
    }

    /// The same limit as on the iPhone, refused before the file is read into memory.
    @Test func aFileOverTheLimitOfAProtectedAttachmentIsRefused() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let outside = try TempFolder()
        try outside.writeBytes("big.bin", [1])
        let big = outside.url.appendingPathComponent("big.bin")
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(LockedAttachment.maximumPlainSize) + 1)
        try handle.close()

        let link = session.openNote?.editor.attachmentProvider?(.files([big]))

        #expect(link == nil)
        #expect(session.attachmentFailure?.message.contains("50") == true)
        #expect(stored(folder).isEmpty)
    }

    /// The panel of "Attachment…" was open while the notes were locked: the files stay where they are.
    @Test func filesPickedForANoteLockedMeanwhileAreNotStored() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        let outside = try TempFolder()
        try outside.writeBytes("Invoice.pdf", imageBytes("pdf"))
        session.lockNotes()
        #expect(await eventually { session.openNote == nil })

        let picked = [AttachmentSource.file(outside.url.appendingPathComponent("Invoice.pdf"))]
        #expect(!session.insertAttachments(picked, into: Self.locked, mode: .embed))

        #expect(session.attachmentFailure != nil)
        #expect(stored(folder).isEmpty)
    }
}

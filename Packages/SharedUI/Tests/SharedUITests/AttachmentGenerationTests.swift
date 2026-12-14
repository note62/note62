import Foundation
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct AttachmentGenerationTests {
    private func session() async throws -> (TempFolder, VaultSession) {
        let folder = try TempFolder()
        try folder.write("Note.md", "# Note\n")
        try folder.writeBytes("attachments/pic.png.n62lock", Array("N62LOCK 1\nold".utf8))
        try folder.writeBytes("attachments/other.png", imageBytes("o"))
        let session = try await makeLockSession(folder, services: lockServices())
        return (folder, session)
    }

    @Test func aReplacedFileOfTheShownAttachmentMovesTheGeneration() async throws {
        let (folder, session) = try await session()
        defer { session.stop() }
        session.openAttachmentPath = "attachments/pic.png.n62lock"
        let before = session.attachmentGeneration
        try folder.writeBytes("attachments/pic.png.n62lock", Array("N62LOCK 1\nnew version".utf8))
        await session.handle([.changed("attachments/pic.png.n62lock")])
        #expect(session.attachmentGeneration != before)
        #expect(session.openAttachmentPath == "attachments/pic.png.n62lock")
    }

    @Test func aChangeOfAnotherFileLeavesTheGenerationAlone() async throws {
        let (_, session) = try await session()
        defer { session.stop() }
        session.openAttachmentPath = "attachments/pic.png.n62lock"
        let before = session.attachmentGeneration
        await session.handle([.changed("Note.md")])
        #expect(session.attachmentGeneration == before)
    }
}

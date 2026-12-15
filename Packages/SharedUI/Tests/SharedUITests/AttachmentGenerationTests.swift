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

    @Test func onlyTheFileItselfOrALostEventCountsAsAChange() {
        let tree = TreeItem(id: "", name: "Vault", kind: .folder)
        func refresh(changed: [String], rescanned: [String], subtrees: [String] = []) -> VaultSession.Refresh {
            VaultSession.Refresh(
                result: .success(tree), changedPaths: changed, rescanned: rescanned, subtrees: subtrees)
        }
        let shown = "attachments/pic.png.n62lock"
        #expect(refresh(changed: [shown], rescanned: []).changes(file: shown))
        #expect(refresh(changed: [], rescanned: [""]).changes(file: shown), "events were lost")
        #expect(!refresh(changed: ["Note.md"], rescanned: []).changes(file: shown))
        #expect(!refresh(changed: ["attachments/new.png"], rescanned: ["attachments"]).changes(file: shown))
        // A folder that was replaced as a whole may hold another file of the same name.
        #expect(refresh(changed: [], rescanned: ["attachments"], subtrees: ["attachments"]).changes(file: shown))
        #expect(!refresh(changed: [], rescanned: ["other"], subtrees: ["other"]).changes(file: shown))
    }
}

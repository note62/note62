import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A hybrid pair on a system without X-Wing: locking a note with attachments refuses as the first step, before an
/// attachment is encrypted, a journal record is written or the open note is closed.
@MainActor
@Suite(.enabled(if: LockKeySuite.hybrid.isSupportedHere)) struct LockSupportAttachmentsTests {
    @Test func lockingANoteWithAttachmentsRefusesBeforeAnythingChanges() async throws {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(session.locks.suite == .hybrid)
        session.open("Secret.md")
        #expect(await eventually { session.openNote?.path == "Secret.md" })

        await LockTesting.$hybridUnavailable.withValue(true) {
            await #expect(throws: NoteLockFailure.hybridUnsupported) { try await session.lockNote("Secret.md") }
        }
        #expect(folder.exists("Secret.md") && folder.exists("attachments/pic.png"))
        #expect(!folder.exists("Secret.md.n62lock") && !folder.exists("attachments/pic.png.n62lock"))
        #expect(session.lockJournal.records().isEmpty && session.lockJournal.pending().isEmpty)
        #expect(session.openNote?.path == "Secret.md", "the open note stays open")
    }

    @Test func attachmentsAreEncryptedWithTheSuiteOfTheNote() async throws {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockNote("Secret.md")
        let note = try fileBytes(folder, "Secret.md.n62lock")
        let attachment = try fileBytes(folder, "attachments/pic.png.n62lock")
        #expect(try LockedFile.suite(of: attachment) == LockedFile.suite(of: note))
    }
}

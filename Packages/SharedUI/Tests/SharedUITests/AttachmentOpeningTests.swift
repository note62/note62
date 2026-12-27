import Foundation
import Testing

@testable import SharedUI

@MainActor @Suite struct AttachmentOpeningTests {
    @Test func anAttachmentOpensAsItsFile() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/attachments/Voice-2026-12-13-0905.m4a", "audio")
        let session = try await makeSession(folder)
        defer { session.stop() }
        let expected = folder.url.appendingPathComponent("Inbox/attachments/Voice-2026-12-13-0905.m4a")
        guard case .file(let url) = session.attachmentOpening(for: "Inbox/attachments/Voice-2026-12-13-0905.m4a")
        else {
            Issue.record("expected a file")
            return
        }
        #expect(url.resolvingSymlinksInPath().path == expected.resolvingSymlinksInPath().path)
    }

    @Test func aMissingPathAndANoteAreNotOpened() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Note.md", "text")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.attachmentOpening(for: "Inbox/attachments/gone.m4a") == .missing)
        #expect(session.attachmentOpening(for: "Inbox/Note.md") == .missing)
        #expect(session.attachmentOpening(for: "../outside.m4a") == .missing)
    }

    @Test func anAttachmentRemovedAfterTheScanIsMissing() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/attachments/a.m4a", "audio")
        let session = try await makeSession(folder)
        defer { session.stop() }
        try folder.remove("Inbox/attachments/a.m4a")
        #expect(session.attachmentOpening(for: "Inbox/attachments/a.m4a") == .missing)
    }

    @Test func anEncryptedFileIsNotHandedToTheSystem() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/Secret.md.n62lock", "cipher")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(session.attachmentOpening(for: "Inbox/Secret.md.n62lock") == .locked)
    }

    /// Quick Look would get the ciphertext: a protected attachment is shown from memory instead (#1393).
    @Test func aProtectedAttachmentIsShownFromMemory() async throws {
        let folder = try TempFolder()
        try folder.write("Inbox/attachments/scan.pdf.n62lock", "cipher")
        let session = try await makeSession(folder)
        defer { session.stop() }
        #expect(
            session.attachmentOpening(for: "Inbox/attachments/scan.pdf.n62lock")
                == .protected("Inbox/attachments/scan.pdf.n62lock"))
    }
}

import Foundation
import IndexKit
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A locked note keeps the BOM and the line endings of the text it holds (issue 252): locking and unlocking move the
/// bytes as they are, and the save of the editor stores the text in the form it was read.
@MainActor
@Suite struct LockedNoteFormTests {
    private static let original = Data("\u{FEFF}# Secret\r\n\r\nline one\r\nline two\r\n".utf8)

    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return session
    }

    @Test(.timeLimit(.minutes(1)))
    func lockingAndUnlockingKeepEveryByte() async throws {
        let folder = try lockNotesFolder()
        try folder.writeBytes("Secret.md", Array(Self.original))
        let session = try await session(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        let plain = try #require(session.locks.currentSession).decrypt(try fileBytes(folder, "Secret.md.n62lock"))
        #expect(plain == Self.original)

        try await session.unlockNotePermanently("Secret.md.n62lock")
        let value1 = try fileBytes(folder, "Secret.md")
        #expect(value1 == Self.original)
    }

    @Test(.timeLimit(.minutes(1)))
    func theSaveOfALockedNoteKeepsItsBOMAndCRLF() async throws {
        let folder = try lockNotesFolder()
        try folder.writeBytes("Secret.md", Array(Self.original))
        let session = try await session(folder)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")

        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("line three", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved })

        let plain = try #require(session.locks.currentSession).decrypt(try fileBytes(folder, "Secret.md.n62lock"))
        // The first save after an edit writes the stable ID too, in the form of the note.
        let id = StableNoteID.derived(path: "Secret.md.n62lock").uuidString.lowercased()
        let frontmatter = "---\r\nnote62-id: \(id)\r\n---\r\n"
        let body = "# Secret\r\n\r\nline one\r\nline two\r\nline three\r\n"
        #expect(plain == Data(("\u{FEFF}" + frontmatter + body).utf8))
    }
}

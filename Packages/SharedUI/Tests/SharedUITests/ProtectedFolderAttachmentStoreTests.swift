import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// An attachment of a note that lies in a protected folder is never written readable (#1393).
@MainActor
@Suite struct ProtectedFolderAttachmentStoreTests {
    /// A protected folder, and a readable note that reached it from outside.
    private func start() async throws -> (TempFolder, VaultSession) {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try folder.write("Private/Outside.md", "# Outside\n")
        return (folder, session)
    }

    @Test func aReadableNoteOfAProtectedFolderGetsAnEncryptedAttachment() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        // Locked: the public key is enough.
        session.locks.lock()

        let stored = session.storeAttachments(
            [.image(Data(imageBytes()), fileExtension: "png")], forNote: "Private/Outside.md")

        let path = try #require(stored.first)
        #expect(!folder.exists(path))
        #expect(try fileBytes(folder, path + ".n62lock").starts(with: Data("N62LOCK 1".utf8)))
        #expect(filesContaining(marker, below: folder.url).isEmpty)
    }

    @Test func withoutTheKeysNothingIsStored() async throws {
        let (folder, session) = try await start()
        defer { session.stop() }
        session.locks.lock()
        try folder.remove(".note62/locked.json")
        try folder.remove(".note62/lock-keys")

        let stored = session.storeAttachments(
            [.image(Data(imageBytes()), fileExtension: "png")], forNote: "Private/Outside.md")

        #expect(stored.isEmpty)
        #expect(session.attachmentFailure != nil)
        #expect(!folder.exists("Private/attachments"))
        #expect(filesContaining(marker, below: folder.url).isEmpty)
    }
}

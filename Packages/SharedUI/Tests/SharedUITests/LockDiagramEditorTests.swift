import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A diagram file that only the protected note shows is encrypted with it, so its editor is settled first (the text
/// typed in it is written, then it is closed), and an editor that outlives the encryption never writes a readable copy.
@MainActor
@Suite struct LockDiagramEditorTests {
    private let typed = "geheim-v-diagramu"

    private func vault() throws -> TempFolder {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n\(secret)\n\n![[flow.puml]]\n")
        try folder.write("flow.puml", "@startuml\nA -> B\n@enduml\n")
        return folder
    }

    private func session(_ folder: TempFolder) async throws -> VaultSession {
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        return session
    }

    @Test(.timeLimit(.minutes(1)))
    func theEditorOfAnEncryptedDiagramIsSettledFirstAndLeavesNoReadableCopy() async throws {
        let folder = try vault()
        let session = try await session(folder)
        let (note, buffer) = try #require(await openForEditing(session, "flow.puml"))
        buffer.type("\(typed)\n", in: note)
        #expect(note.isDirty)

        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        // The typed text was written before the file was encrypted, so it is in the protected file.
        let plain = try #require(session.locks.currentSession).decrypt(try fileBytes(folder, "flow.puml.n62lock"))
        #expect(dataContains(plain, typed))
        #expect(!folder.exists("flow.puml") && session.openNote?.path != "flow.puml")
        session.stop()
        #expect(filesContaining(typed, below: folder.url).isEmpty, "no readable file holds the text of the diagram")
        let copies = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).filter {
            $0.contains("local copy")
        }
        #expect(copies.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anEditorWhoseFileWasEncryptedElsewhereKeepsTheTextInAnEncryptedCopyOnly() async throws {
        let folder = try vault()
        let session = try await session(folder)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "flow.puml"))
        buffer.type("\(typed)\n", in: note)
        // Another device encrypted the diagram: the encrypted file is there and the readable one was replaced.
        let encrypted = try LockedFile.encrypt(
            Data("@startuml\nA -> C\n@enduml\n".utf8), to: try session.locks.publicKey())
        try encrypted.write(to: folder.url.appendingPathComponent("flow.puml.n62lock"))
        try folder.replaceByRename("flow.puml", "@startuml\nA -> D\n@enduml\n")

        #expect(note.close())
        let copies = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).filter {
            $0.contains("local copy")
        }
        #expect(copies == ["flow (local copy).puml.n62lock"])
        #expect(!dataContains(try fileBytes(folder, "flow (local copy).puml.n62lock"), typed))
        #expect(filesContaining(typed, below: folder.url).isEmpty)
    }
}

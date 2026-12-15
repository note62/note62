import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// The session ends while a note with unsaved text is being locked: its write is refused until the lock is done, and
/// the copy of the typed text must not be readable, although the `.n62lock` twin is not there yet.
@MainActor
@Suite struct LockedNoteBeingLockedCopyTests {
    @Test(.timeLimit(.minutes(1)))
    func aNoteBeingLockedKeepsItsTextInAnEncryptedCopyOnly() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let (note, buffer) = try #require(await openForEditing(session, "Secret.md"))
        buffer.type("zmena-z-editoru\n", in: note)
        let key = try #require(session.locks.currentSession)
        session.vault.lockGate.begin(["Secret.md"])
        defer { session.vault.lockGate.end(["Secret.md"]) }

        session.stop()
        let copies = try FileManager.default.subpathsOfDirectory(atPath: folder.url.path)
            .filter { $0.contains("local copy") }
        #expect(copies == ["Secret (local copy).md.n62lock"])
        #expect(filesContaining("zmena-z-editoru", below: folder.url).isEmpty)
        let plain = try key.decrypt(try fileBytes(folder, "Secret (local copy).md.n62lock"))
        #expect(dataContains(plain, "zmena-z-editoru"))
    }
}

import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// Quitting with typed text that nowhere can be kept (issue 258): the app asks the user first.
@MainActor
@Suite struct QuitWithUnsavedLockedTextTests {
    /// Quitting would lose that text (issue 258): the app can ask the user before it ends the session.
    @Test(.timeLimit(.minutes(1)))
    func aPlainNoteLockedElsewhereWithoutAKeyIsReportedAsAtRiskOnQuit() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Secret.md"))
        #expect(session.notesAtRiskOnQuit().isEmpty)
        buffer.type("zmena-z-editoru\n", in: note)
        try folder.remove("Secret.md")
        try Data("encrypted elsewhere".utf8).write(to: folder.absolute("Secret.md.n62lock"))

        #expect(session.notesAtRiskOnQuit() == ["Secret.md"])
        #expect(
            try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).filter { $0.contains("local copy") }
                .isEmpty)
    }

    /// With a key the text goes to an encrypted copy, so there is nothing to warn about.
    @Test(.timeLimit(.minutes(1)))
    func aPlainNoteLockedElsewhereWithAKeyIsNotAtRiskOnQuit() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Secret.md"))
        buffer.type("zmena-z-editoru\n", in: note)
        let theirs = try LockedFile.encrypt(Data("# Secret\n".utf8), to: try session.locks.publicKey())
        try folder.remove("Secret.md")
        try theirs.write(to: folder.absolute("Secret.md.n62lock"), options: .atomic)

        #expect(session.notesAtRiskOnQuit().isEmpty)
    }
}

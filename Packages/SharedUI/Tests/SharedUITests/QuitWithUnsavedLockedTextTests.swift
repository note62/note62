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

    /// The vault folder cannot be written (full disk, lost permission or drive): neither the note nor a copy can be
    /// stored, so quitting asks (#1251).
    @Test(.timeLimit(.minutes(1)))
    func textThatCannotBeWrittenAnywhereIsReportedAsAtRiskOnQuit() async throws {
        let opened = try await openSecret()
        let (folder, session) = (opened.folder, opened.session)
        let (note, buffer) = (opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("typed-text\n", in: note)
        try setPermissions(folder, 0o500)
        defer { try? setPermissions(folder, 0o700) }

        #expect(session.notesAtRiskOnQuit() == ["Secret.md"])
        session.quitWasCancelled()
        #expect(session.notesAtRiskOnQuit() == ["Secret.md"])
        #expect(try copies(folder).isEmpty)
        #expect(note.isDirty)
    }

    @Test(.timeLimit(.minutes(1)))
    func textThatTheNoteTakesNeedsNoQuestionAndNoCopy() async throws {
        let opened = try await openSecret()
        let (folder, session) = (opened.folder, opened.session)
        let (note, buffer) = (opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("typed-text\n", in: note)

        #expect(session.notesAtRiskOnQuit().isEmpty)
        #expect(try copies(folder).isEmpty)
    }

    /// A conflict keeps the file of the other program: the text is safe only in the copy, which is written once.
    @Test(.timeLimit(.minutes(1)))
    func aConflictKeepsTheTextInOneCopy() async throws {
        let opened = try await openSecret()
        let (folder, session) = (opened.folder, opened.session)
        let (note, buffer) = (opened.note, opened.buffer)
        buffer.type("typed-text\n", in: note)
        try folder.replaceByRename("Secret.md", "# Theirs\n")

        #expect(session.notesAtRiskOnQuit().isEmpty)
        #expect(session.notesAtRiskOnQuit().isEmpty)
        session.stop()

        #expect(try copies(folder) == ["Secret (local copy).md"])
        #expect(try folder.readText("Secret (local copy).md").contains("typed-text"))
        #expect(try folder.readText("Secret.md") == "# Theirs\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func dontQuitTakesTheCopyBackAndQuittingAgainLeavesOne() async throws {
        let opened = try await openSecret()
        let (folder, session) = (opened.folder, opened.session)
        let (note, buffer) = (opened.note, opened.buffer)
        buffer.type("typed-text\n", in: note)
        try folder.replaceByRename("Secret.md", "# Theirs\n")

        #expect(session.notesAtRiskOnQuit().isEmpty)
        session.quitWasCancelled()
        #expect(try copies(folder).isEmpty)
        buffer.type("more\n", in: note)
        #expect(session.notesAtRiskOnQuit().isEmpty)
        session.stop()

        #expect(try copies(folder) == ["Secret (local copy).md"])
        #expect(try folder.readText("Secret (local copy).md").contains("more"))
    }

    /// The note can be saved after all while the app is still ending: the copy made for the quit is not needed.
    @Test(.timeLimit(.minutes(1)))
    func aNoteSavedAfterTheCheckLeavesNoCopy() async throws {
        let opened = try await openSecret()
        let (folder, session) = (opened.folder, opened.session)
        let (note, buffer) = (opened.note, opened.buffer)
        buffer.type("typed-text\n", in: note)
        try folder.replaceByRename("Secret.md", "# Theirs\n")
        #expect(session.notesAtRiskOnQuit().isEmpty)

        note.resolveConflict(.keepLocal)
        session.stop()

        #expect(try copies(folder).isEmpty)
        #expect(try folder.readText("Secret.md").contains("typed-text"))
    }

    /// A copy somebody changed meanwhile is not theirs to delete.
    @Test(.timeLimit(.minutes(1)))
    func aCopyThatWasChangedIsNotRemoved() async throws {
        let opened = try await openSecret()
        let (folder, session) = (opened.folder, opened.session)
        let (note, buffer) = (opened.note, opened.buffer)
        defer { session.stop() }
        buffer.type("typed-text\n", in: note)
        try folder.replaceByRename("Secret.md", "# Theirs\n")
        #expect(session.notesAtRiskOnQuit().isEmpty)
        try folder.write("Secret (local copy).md", "edited\n")

        session.quitWasCancelled()

        #expect(try folder.readText("Secret (local copy).md") == "edited\n")
    }

    @Test(.timeLimit(.minutes(1)))
    func aLockedNoteThatCannotBeWrittenIsAtRiskAndGetsNoReadableCopy() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        defer { session.stop() }
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        let (note, buffer) = try #require(await openForEditing(session, "Secret.md.n62lock"))
        buffer.type("typed-text\n", in: note)
        try setPermissions(folder, 0o500)
        defer { try? setPermissions(folder, 0o700) }

        #expect(session.notesAtRiskOnQuit() == ["Secret.md.n62lock"])
        try setPermissions(folder, 0o700)
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.url.path) {
            let bytes = (try? Data(contentsOf: folder.absolute(file))) ?? Data()
            #expect(bytes.range(of: Data("typed-text".utf8)) == nil, "\(file)")
        }
    }

    private struct Opened {
        let folder: TempFolder
        let session: VaultSession
        let note: OpenNote
        let buffer: FakeBuffer
    }

    private func openSecret() async throws -> Opened {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        let (note, buffer) = try #require(await openForEditing(session, "Secret.md"))
        return Opened(folder: folder, session: session, note: note, buffer: buffer)
    }

    private func setPermissions(_ folder: TempFolder, _ mode: Int) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.url.path)
    }

    private func copies(_ folder: TempFolder) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.url.path).filter { $0.contains("local copy") }
    }
}

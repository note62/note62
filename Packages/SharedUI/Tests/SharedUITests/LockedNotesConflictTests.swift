import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A save that finds the file changed by somebody else (issue 223) while notes are locked, unlocked or closed: the
/// typed text is never written over the other version, never lands in a readable copy of a note that is being locked,
/// and is never lost silently. The watcher is made so slow that it reports nothing in time.
@MainActor
@Suite struct LockedNotesConflictTests {
    private func localCopies(_ folder: TempFolder) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.url.path).filter { $0.contains("local copy") }
    }

    private func unlockedSession(_ folder: TempFolder, lockFirst: Bool) async throws -> VaultSession {
        let session = try await makeLockSession(
            folder, services: lockServices(), pollInterval: 3600, autosave: .seconds(3600))
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        if lockFirst {
            try await session.lockNote("Secret.md")
            try await session.locks.unlock(password: "pw")
        }
        return session
    }

    private func openLocked(_ session: VaultSession) async throws -> (OpenNote, FakeBuffer) {
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        return (note, buffer)
    }

    /// Replaces the locked file as another device would; returns the bytes.
    private func replaceLocked(_ session: VaultSession, _ folder: TempFolder, _ text: String) throws -> Data {
        let encrypted = try LockedFile.encrypt(Data(text.utf8), to: try session.locks.publicKey())
        try encrypted.write(to: folder.url.appendingPathComponent("Secret.md.n62lock"), options: .atomic)
        return encrypted
    }

    // MARK: - Locking and unlocking with a change nobody has reported

    @Test(.timeLimit(.minutes(1)))
    func lockingANoteWhoseFileChangedUnnoticedIsRefusedAndMakesNoReadableCopy() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: false)
        defer { session.stop() }
        let (note, buffer) = try #require(await openForEditing(session, "Secret.md"))
        buffer.type("zmena-z-editoru\n", in: note)
        try folder.replaceByRename("Secret.md", "# Secret\n\nprepsano jinym programem\n")

        await #expect(throws: NoteLockFailure.conflict("Secret.md")) { try await session.lockNote("Secret.md") }
        #expect(try localCopies(folder).isEmpty)
        #expect(!folder.exists("Secret.md.n62lock"))
        #expect(try folder.readText("Secret.md") == "# Secret\n\nprepsano jinym programem\n")
        #expect(note.conflict != nil)
        #expect(note.isDirty)
    }

    @Test(.timeLimit(.minutes(1)))
    func unlockingANoteForGoodWhoseFileChangedUnnoticedIsRefusedAndWritesNoPlainFile() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        let theirs = try replaceLocked(session, folder, "# Secret\n\nz jineho zarizeni\n")

        await #expect(throws: NoteLockFailure.conflict("Secret.md.n62lock")) {
            try await session.unlockNotePermanently("Secret.md.n62lock")
        }
        #expect(!folder.exists("Secret.md"))
        #expect(try localCopies(folder).isEmpty)
        #expect(try fileBytes(folder, "Secret.md.n62lock") == theirs)
        #expect(note.isDirty)
        #expect(note.conflict != nil)
    }

    /// A note that was closed with a failed write is written before its folder is locked; when the file has changed
    /// meanwhile, the locking is refused with the conflict as the reason.
    @Test(.timeLimit(.minutes(1)))
    func lockingAFolderRefusesAClosedNoteWhoseFileChangedMeanwhile() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.select("Private/One.md")
        #expect(await eventually { session.openNote?.path == "Private/One.md" })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        try folder.remove("Private")
        try folder.write("Private", "in the way")
        buffer.type(" late", in: note)
        session.select("Public.md")
        #expect(await eventually { session.openNote?.path == "Public.md" })
        #expect(session.unsavedClosedNotes.count == 1)
        try folder.remove("Private")
        try folder.write("Private/One.md", "# One\n\nchanged by another program\n")
        #expect(await eventually { session.root.item(at: "Private/One.md")?.kind == .note })

        await #expect(throws: NoteLockFailure.conflict("Private/One.md")) {
            try await session.lockNote("Private/One.md")
        }
        #expect(!folder.exists("Private/One.md.n62lock"))
        #expect(try folder.readText("Private/One.md") == "# One\n\nchanged by another program\n")
        #expect(session.unsavedClosedNotes.count == 1)
        withExtendedLifetime(buffer) {}
    }

    // MARK: - Closing a locked note with a conflict

    @Test(.timeLimit(.minutes(1)))
    func closingALockedNoteWithAConflictKeepsTheTextInAnEncryptedCopyOnly() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        let theirs = try replaceLocked(session, folder, "# Secret\n\nz jineho zarizeni\n")

        #expect(note.close())
        #expect(try fileBytes(folder, "Secret.md.n62lock") == theirs)
        #expect(try localCopies(folder) == ["Secret (local copy).md.n62lock"])
        let copy = try fileBytes(folder, "Secret (local copy).md.n62lock")
        #expect(!dataContains(copy, "zmena-z-editoru"))
        let plain = try #require(session.locks.currentSession).decrypt(copy)
        #expect(dataContains(plain, "zmena-z-editoru"))
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingTheSessionKeepsTheTextOfALockedNoteInAnEncryptedCopy() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        _ = try replaceLocked(session, folder, "# Secret\n\nz jineho zarizeni\n")
        let key = try #require(session.locks.currentSession)
        session.stop()
        #expect(try localCopies(folder) == ["Secret (local copy).md.n62lock"])
        let plain = try key.decrypt(try fileBytes(folder, "Secret (local copy).md.n62lock"))
        #expect(dataContains(plain, "zmena-z-editoru"))
    }

    // MARK: - What is in the place of a locked note

    @Test(.timeLimit(.minutes(1)))
    func anOrdinaryNoteInThePlaceOfALockedOneIsNotGivenALockedFileBesideIt() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        try folder.remove("Secret.md.n62lock")
        try folder.write("Secret.md", "# Secret\n\nobycejna poznamka\n")

        note.flushNow()
        #expect(!folder.exists("Secret.md.n62lock"))
        #expect(try folder.readText("Secret.md") == "# Secret\n\nobycejna poznamka\n")
        #expect(note.isDirty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aFolderInThePlaceOfALockedNoteIsNotReplaced() async throws {
        let folder = try lockNotesFolder()
        let session = try await unlockedSession(folder, lockFirst: true)
        defer { session.stop() }
        let (note, buffer) = try await openLocked(session)
        buffer.type("zmena-z-editoru\n", in: note)
        try folder.remove("Secret.md.n62lock")
        try folder.makeFolder("Secret.md.n62lock")

        note.flushNow()
        guard case .failed = note.status else {
            Issue.record("the write must fail, got \(note.status)")
            return
        }
        var isFolder: ObjCBool = false
        #expect(
            FileManager.default.fileExists(
                atPath: folder.absolute("Secret.md.n62lock").path, isDirectory: &isFolder))
        #expect(isFolder.boolValue)
        #expect(note.isDirty)
    }
}

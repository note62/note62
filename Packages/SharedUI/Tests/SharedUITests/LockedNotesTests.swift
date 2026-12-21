import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct LockedNotesTests {
    // MARK: - Locking notes

    @Test func lockingReplacesTheNoteWithAnEncryptedFile() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        await #expect(throws: NoteLockFailure.notConfigured) { try await session.lockNote("Secret.md") }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)

        try await session.lockNote("Secret.md")
        #expect(!folder.exists("Secret.md"))
        let locked = try fileBytes(folder, "Secret.md.n62lock")
        #expect(locked.starts(with: Data("N62LOCK 1".utf8)))
        #expect(!dataContains(locked, secret))
        let item = try #require(session.root.item(at: "Secret.md.n62lock"))
        #expect(item.kind == .note && item.isLocked)
        #expect(item.displayName == "Secret")
        #expect(session.root.item(at: "Secret.md") == nil)

        // Neither a locked note nor a plain one can be locked again (and a missing one not at all).
        await #expect(throws: NoteLockFailure.notAvailable("Secret.md.n62lock")) {
            try await session.lockNote("Secret.md.n62lock")
        }
        await #expect(throws: NoteLockFailure.notAvailable("Missing.md")) { try await session.lockNote("Missing.md") }
    }

    @Test func lockingNeedsNoPasswordOnceTheKeysExist() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.lockNotes()
        try await session.lockNote("Secret.md")
        #expect(folder.exists("Secret.md.n62lock"))
        #expect(session.locks.state == .locked)
    }

    @Test func anExistingLockedFileIsNeverReplaced() async throws {
        let folder = try lockNotesFolder()
        try folder.write("Secret.md.n62lock", "not mine\n")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        await #expect(throws: NoteLockFailure.destinationExists("Secret.md.n62lock")) {
            try await session.lockNote("Secret.md")
        }
        #expect(try fileBytes(folder, "Secret.md.n62lock") == Data("not mine\n".utf8))
        #expect(folder.exists("Secret.md"), "the plain note stays when it could not be locked")
    }

    @Test func aLockedNoteShowsTheLockUntilUnlocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        session.lockNotes()

        session.open("Secret.md.n62lock")
        #expect(await eventually { session.note == .locked(path: "Secret.md.n62lock") })
        #expect(session.openNote == nil)

        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.openNote != nil })
        let text = try #require(session.openNote).text
        #expect(text.contains(secret))
        // The state holds the text of the file; the editor adds the stable ID to it.
        let disk = try #require(session.openNote).editor.baseline
        #expect(session.note == .loaded(path: "Secret.md.n62lock", text: disk))
    }

    @Test func savingAnUnlockedNoteEncryptsAndLeavesNoPlainFile() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")  // locking the note locked the session
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)

        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("zmena-po-odemceni\n", in: note)
        note.saveNow()
        #expect(await eventually { note.status == .saved })

        let onDisk = try fileBytes(folder, "Secret.md.n62lock")
        #expect(!dataContains(onDisk, "zmena-po-odemceni"))
        #expect(!dataContains(onDisk, secret))
        let plain = try LockSession(
            primary: try unlockedKey(folder, password: "pw"),
            keyFiles: try LockKeyStorage(vaultRoot: folder.url).loadKeyFiles()
        ).decrypt(onDisk)
        #expect(dataContains(plain, "zmena-po-odemceni"))
        // No temporary file, no plain copy anywhere below the vault.
        #expect(filesContaining("zmena-po-odemceni", below: folder.url).isEmpty)
        #expect(
            filesContaining(secret, below: folder.url).filter {
                !$0.hasSuffix("Private/One.md") && !$0.hasSuffix("Two.md")
            }.isEmpty)
        #expect(!folder.exists("Secret.md"))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.url.path)
        #expect(!names.contains { $0.contains("tmp") })
    }

    /// A locked note is saved only while its file is the one the editor read or wrote last (issue 223); the bytes
    /// cannot be compared as text without the key, so they are compared as a hash.
    @Test(.timeLimit(.minutes(1)))
    func aLockedNoteThatChangedOnDiskUnnoticedIsNotOverwrittenBySavingIt() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)

        // Another device wrote the note; this session does not know yet (the file is changed under the watcher).
        let theirs = "# Secret\n\nwritten elsewhere\n"
        let key = try session.locks.publicKey()
        let encrypted = try LockedFile.encrypt(Data(theirs.utf8), to: key)
        try encrypted.write(to: folder.url.appendingPathComponent("Secret.md.n62lock"), options: .atomic)
        buffer.type("zmena-z-editoru\n", in: note)
        note.flushNow()
        #expect(note.conflict?.disk == theirs)
        // Nothing was written over the other version.
        #expect(try fileBytes(folder, "Secret.md.n62lock") == encrypted)
        #expect(note.isDirty)
    }

    @Test func lockingSavesTheOpenNoteAndDropsItsText() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")  // locking the note locked the session
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("neulozeno-pri-zamknuti\n", in: note)

        #expect(session.lockNotes())  // the change is written (encrypted) before the key goes
        #expect(session.openNote == nil)
        #expect(session.note == .locked(path: "Secret.md.n62lock"))
        #expect(!dataContains(try fileBytes(folder, "Secret.md.n62lock"), "neulozeno-pri-zamknuti"))

        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.openNote != nil })
        #expect(try #require(session.openNote).text.contains("neulozeno-pri-zamknuti"))
    }

    /// Going to the background (iOS) locks at once, with the idle timeout still running and an unsaved edit in the
    /// editor; the control center and the like (`.inactive`) do not lock.
    @Test func theBackgroundLocksAtOnceAndInactiveDoesNot() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(idle: 300))
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")  // locking the note locked the session
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("pred-pozadim\n", in: note)

        #expect(session.scenePhaseDidChange(to: .inactive))
        #expect(session.locks.state == .unlocked)
        #expect(session.openNote != nil)
        #expect(session.scenePhaseDidChange(to: .active))
        #expect(session.locks.state == .unlocked)

        #expect(session.scenePhaseDidChange(to: .background))
        #expect(session.locks.state == .locked)
        #expect(session.openNote == nil)
        let locked = try fileBytes(folder, "Secret.md.n62lock")
        #expect(!dataContains(locked, "pred-pozadim"))
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.openNote != nil })
        let reopened = try #require(session.openNote)
        #expect(reopened.text.contains("pred-pozadim"))
        withExtendedLifetime(buffer) {}
    }

    /// An open note that cannot be saved keeps the notes open at the background too, and says so.
    @Test func theBackgroundDoesNotLockWhenTheNoteCannotBeSaved() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        session.open("Secret.md.n62lock")
        #expect(await eventually { session.openNote != nil })
        let note = try #require(session.openNote)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("x", in: note)
        try folder.remove("Secret.md.n62lock")
        try FileManager.default.createDirectory(
            at: folder.url.appendingPathComponent("Secret.md.n62lock"), withIntermediateDirectories: true)
        #expect(!session.scenePhaseDidChange(to: .background))
        #expect(session.locks.state == .unlocked)
        #expect(session.locks.lockBlocked)
        withExtendedLifetime(buffer) {}
    }

    private func unlockedKey(_ folder: TempFolder, password: String) throws -> UnlockedKey {
        let storage = LockKeyStorage(vaultRoot: folder.url)
        let index = try #require(try storage.loadIndex())
        let file = try #require(try storage.loadKeyFiles().first { $0.kid == index.primaryKid })
        return try file.unlock(password: password, policy: .testing)
    }

    // MARK: - Unlocking for good, folders, tabs

    @Test func unlockingForGoodRestoresThePlainNote() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let original = try fileBytes(folder, "Secret.md")
        try await session.lockNote("Secret.md")
        session.lockNotes()
        await #expect(throws: NoteLockFailure.notUnlocked) {
            try await session.unlockNotePermanently("Secret.md.n62lock")
        }

        try await session.locks.unlock(password: "pw")
        try await session.unlockNotePermanently("Secret.md.n62lock")
        #expect(try fileBytes(folder, "Secret.md") == original)
        #expect(!folder.exists("Secret.md.n62lock"))
        #expect(session.root.item(at: "Secret.md")?.isLocked == false)
    }

    @Test func lockingAFolderLocksEveryNoteInIt() async throws {
        let folder = try lockNotesFolder()
        try folder.write("Private/Deep/Two.md.n62lock", "occupied\n")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)

        let result = try await session.lockFolder("Private")
        #expect(result.succeeded == ["Private/One.md.n62lock"])
        #expect(
            result.failures == [
                .init(path: "Private/Deep/Two.md", reason: .destinationExists("Private/Deep/Two.md.n62lock"))
            ])
        #expect(folder.exists("Private/Deep/Two.md"))
        #expect(!folder.exists("Private/One.md"))
        #expect(folder.exists("Public.md"), "other folders stay as they are")

        // Locking the notes locks the session: unlocking for good needs the password again.
        try await session.locks.unlock(password: "pw")
        try await session.unlockNotePermanently("Private/One.md.n62lock")
        let all = try await session.unlockFolderPermanently("Private")
        // What is left is the file that only looks locked: it cannot be decrypted and stays as it is.
        #expect(all.succeeded.isEmpty)
        #expect(all.failures.map(\.path) == ["Private/Deep/Two.md.n62lock"])
        #expect(try fileBytes(folder, "Private/Deep/Two.md.n62lock") == Data("occupied\n".utf8))
    }

    @Test func theOpenNoteAndItsTabFollowTheRename() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.open("Secret.md")
        #expect(await eventually { session.openNote?.path == "Secret.md" })

        try await session.lockNote("Secret.md")
        #expect(session.tabs.first?.path == "Secret.md.n62lock")
        #expect(await eventually { session.note == .locked(path: "Secret.md.n62lock") })
        try await session.locks.unlock(password: "pw")
        #expect(await eventually { session.openNote?.path == "Secret.md.n62lock" })
        #expect(session.selection == nil || session.selection == "Secret.md.n62lock")
        // Unlocked: the note is open and editable.
        #expect(try #require(session.openNote).text.contains(secret))
    }

    @Test func lockedNotesKeepTheirNameInQuickOpen() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        let candidates = await session.quickOpenCandidates()
        let found = try #require(candidates.first { $0.path == "Secret.md.n62lock" })
        #expect(found.title == "Secret")
    }

}

import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct LockedFoldersTests {
    // MARK: - The session locks with the note

    @Test func lockingANoteHidesItEvenWhenTheSessionWasUnlocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(session.locks.state == .unlocked)
        session.open("Secret.md")
        #expect(await eventually { session.note.path == "Secret.md" && session.openNote != nil })

        try await session.lockNote("Secret.md")
        #expect(session.locks.state == .locked)
        #expect(await eventually { session.note == .locked(path: "Secret.md.n62lock") })
        #expect(session.openNote == nil)
    }

    @Test func lockingAFolderLocksTheSessionToo() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let result = try await session.lockFolder("Private")
        #expect(result.failures.isEmpty)
        #expect(session.locks.state == .locked)
        // A later unlock keeps working and the notes can be opened with the password.
        try await session.locks.unlock(password: "pw")
        #expect(session.locks.state == .unlocked)
    }

    // MARK: - Locked folders

    @Test func lockingAFolderMarksItAndNewNotesAreBornLocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        #expect(session.lockedFolders == ["Private"])
        #expect(session.isInLockedFolder("Private/Deep"))
        #expect(folder.exists(".note62/locked-folders"))

        let path = try #require(
            await session.createNote(named: "Novy", in: "Private/Deep", text: "# Novy\n\n\(secret)\n"))
        #expect(path == "Private/Deep/Novy.md.n62lock")
        #expect(!folder.exists("Private/Deep/Novy.md"))
        let bytes = try fileBytes(folder, path)
        #expect(bytes.starts(with: Data("N62LOCK 1".utf8)))
        #expect(!dataContains(bytes, secret))
        #expect(filesContaining(secret, below: folder.url.appendingPathComponent("Private")).isEmpty)

        // The same name again: the next number, and a plain folder is not affected.
        let second = try #require(await session.createNote(named: "Novy", in: "Private/Deep"))
        #expect(second == "Private/Deep/Novy 2.md.n62lock")
        let plain = try #require(await session.createNote(named: "Obycejna", in: "", text: "# x\n"))
        #expect(plain == "Obycejna.md")
    }

    @Test func aTemplateAndTheDailyNoteInALockedFolderAreLockedToo() async throws {
        let folder = try lockNotesFolder()
        try folder.write("Templates/Sablona.md", "# {{title}}\n\n\(secret)\n")
        try folder.write(".note62/settings.json", #"{"dailyFolder":"Private/Daily","dailyFormat":"yyyy-MM-dd"}"#)
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")

        let created = try #require(
            await session.createNote(fromTemplate: "Templates/Sablona.md", named: "Z sablony", in: "Private"))
        #expect(created == "Private/Z sablony.md.n62lock")
        #expect(!dataContains(try fileBytes(folder, created), secret))

        let daily = try #require(await session.openDailyNote())
        #expect(daily.hasPrefix("Private/Daily/") && daily.hasSuffix(".md.n62lock"))
        #expect(folder.exists(daily))
    }

    @Test func aNoteMovedIntoALockedFolderGetsLocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")

        let model = try #require(session.moveModel(for: "Public.md", into: "Private"))
        await model.submit()
        await model.confirm()
        #expect(await eventually { folder.exists("Private/Public.md.n62lock") })
        #expect(!folder.exists("Private/Public.md"))
        #expect(!dataContains(try fileBytes(folder, "Private/Public.md.n62lock"), "nic zvlastniho"))
    }

    @Test func unlockingAFolderForGoodRemovesTheMark() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        await #expect(throws: NoteLockFailure.notUnlocked) { try await session.unlockFolderPermanently("Private") }
        #expect(session.lockedFolders == ["Private"], "a refused unlock keeps the mark")

        try await session.locks.unlock(password: "pw")
        let result = try await session.unlockFolderPermanently("Private")
        #expect(result.failures.isEmpty)
        #expect(session.lockedFolders.isEmpty)
        let path = try #require(await session.createNote(named: "Plain", in: "Private"))
        #expect(path == "Private/Plain.md")
    }

    @Test func aLockedFolderWithoutReadableKeysNeverGetsAPlainNote() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(".note62/locked.json"))
        let path = await session.createNote(named: "Nope", in: "Private")
        #expect(path == nil)
        #expect(!folder.exists("Private/Nope.md"))
    }

    @Test func aFolderMarkMovesWithTheFolder() async throws {
        let folder = try lockNotesFolder()
        try folder.write("Elsewhere/Keep.md", "# k\n")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        session.remapLockedFolders([(from: "Private", to: "Elsewhere/Private")])
        #expect(session.lockedFolders == ["Elsewhere/Private"])
    }

    @Test func aMoveIntoALockedFolderOffersNoUndoAndFailuresAreReported() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices(), indexed: true)
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        let model = try #require(session.moveModel(for: "Public.md", into: "Private"))
        await model.submit()
        await model.confirm()
        #expect(await eventually { folder.exists("Private/Public.md.n62lock") })
        #expect(session.lastRefactor == nil)
        #expect(session.unprotectedMovedNotes.isEmpty)

        // The keys vanish: the next move leaves a plain note, and the session says so.
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(".note62/locked.json"))
        let second = try #require(session.moveModel(for: "Secret.md", into: "Private"))
        await second.submit()
        await second.confirm()
        #expect(await eventually { session.unprotectedMovedNotes == ["Private/Secret.md"] })
    }

    @Test func aLinkedNoteBesideALockedNoteIsLocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        session.createLinkedNote(named: "Dalsi", besides: "Private/One.md.n62lock")
        #expect(await eventually { folder.exists("Private/Dalsi.md.n62lock") })
        #expect(!folder.exists("Private/Dalsi.md"))
    }

    @Test func lockingAFolderOfLockedNotesStillLocksTheSession() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        let again = try await session.lockFolder("Private")
        #expect(again.succeeded.isEmpty && again.failures.isEmpty)
        #expect(session.locks.state == .locked)
    }

    @Test func aNoteDroppedIntoALockedFolderIsLocked() async throws {
        let folder = try lockNotesFolder()
        let outside = try TempFolder()
        try outside.write("Dropped.md", "# Dropped\n\n\(secret)\n")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        session.importFiles([outside.url.appendingPathComponent("Dropped.md")], intoFolder: "Private")
        #expect(
            await eventually { folder.exists("Private/Dropped.md.n62lock") && !folder.exists("Private/Dropped.md") })
        #expect(!dataContains(try fileBytes(folder, "Private/Dropped.md.n62lock"), secret))

        // Without the keys the note is refused, never stored as plain text.
        try FileManager.default.removeItem(at: folder.url.appendingPathComponent(".note62/locked.json"))
        let refused = session.importFiles([outside.url.appendingPathComponent("Dropped.md")], intoFolder: "Private")
        #expect(refused.isEmpty)
        #expect(session.attachmentFailure != nil)
        #expect(!folder.exists("Private/Dropped-2.md"))
    }

    /// A readable note left in a protected folder (its locking failed) keeps its name: a note dropped there with the
    /// same name is encrypted under the next free one, not as `A.md.n62lock` beside `A.md` (the same note name).
    @Test func aNoteDroppedBesideAReadableNoteOfTheSameNameGetsAFreeName() async throws {
        let folder = try lockNotesFolder()
        let outside = try TempFolder()
        try outside.write("Left.md", "# Dropped\n")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        try folder.write("Private/Left.md", "# Left readable\n")
        await session.reload()
        let stored = session.importFiles([outside.url.appendingPathComponent("Left.md")], intoFolder: "Private")
        #expect(stored == ["Private/Left-2.md.n62lock"])
        #expect(!folder.exists("Private/Left.md.n62lock"))
        #expect(String(data: try fileBytes(folder, "Private/Left.md"), encoding: .utf8) == "# Left readable\n")
    }

    /// A protected note dropped into a protected folder (a backup of the vault) is stored as it is, not encrypted a
    /// second time; a file that only has the name is refused.
    @Test func aProtectedNoteDroppedIntoALockedFolderIsKeptAsItIs() async throws {
        let folder = try lockNotesFolder()
        let outside = try TempFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        let container = try fileBytes(folder, "Private/One.md.n62lock")
        try outside.writeBytes("Backup.md.n62lock", [UInt8](container))
        try outside.write("Fake.md.n62lock", "# Fake\n\n\(secret)\n")
        let stored = session.importFiles(
            [outside.url.appendingPathComponent("Backup.md.n62lock")], intoFolder: "Private")
        #expect(stored == ["Private/Backup.md.n62lock"])
        #expect(try fileBytes(folder, "Private/Backup.md.n62lock") == container)
        #expect(!folder.exists("Private/Backup.md.n62lock.n62lock"))
        let refused = session.importFiles(
            [outside.url.appendingPathComponent("Fake.md.n62lock")], intoFolder: "Private")
        #expect(refused.isEmpty)
        #expect(session.attachmentFailure != nil)
        #expect(!folder.exists("Private/Fake.md.n62lock"))
    }

    @Test func aFailedMarkOfAMovedFolderKeepsTheOldMarkAndIsReported() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        _ = try await session.lockFolder("Private")
        // The metadata folder cannot be written: the new mark fails, the old one stays.
        let marks = folder.url.appendingPathComponent(".note62/locked-folders")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: marks.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: marks.path) }
        let failed = session.remapLockedFolders([(from: "Private", to: "Moved")])
        #expect(failed == ["Moved"])
        #expect(session.lockedFolders == ["Private"])
    }

    // MARK: - The Keychain failure is reported

    @Test func aFailedKeychainWriteIsReportedAndThePasswordStillWorks() async throws {
        let folder = try lockNotesFolder()
        let store = MemoryKeyStore()
        await store.setFailsToStore(true)
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        defer { session.stop() }
        #expect(!session.locks.deviceKeyStoreFailed)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(session.locks.deviceKeyStoreFailed)
        session.lockNotes()
        try await session.locks.unlock(password: "pw")
        #expect(session.locks.state == .unlocked)
        #expect(session.locks.deviceKeyStoreFailed)

        // Once the Keychain works, the notice goes away.
        await store.setFailsToStore(false)
        session.lockNotes()
        try await session.locks.unlock(password: "pw")
        #expect(!session.locks.deviceKeyStoreFailed)
    }
}

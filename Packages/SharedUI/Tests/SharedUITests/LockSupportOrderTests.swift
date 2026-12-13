import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

/// A hybrid pair on a system without X-Wing: the support check is the first step of every action, before any state changes
/// (marks, the open note, the observers of the protection that delete the agent conversations when sealing fails).
@MainActor
@Suite(.enabled(if: LockKeySuite.hybrid.isSupportedHere)) struct LockSupportOrderTests {
    private final class Calls {
        var told = 0
    }

    private func hybridSession(
        _ folder: TempFolder, store: (any LockDeviceKeyStore)? = nil
    ) async throws -> VaultSession {
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(session.locks.suite == .hybrid)
        return session
    }

    @Test func lockingANoteRefusesBeforeAnythingChanges() async throws {
        let folder = try lockNotesFolder()
        let session = try await hybridSession(folder)
        defer { session.stop() }
        session.open("Secret.md")
        #expect(await eventually { session.openNote?.path == "Secret.md" })
        let calls = Calls()
        let remove = session.observeProtection { _ in calls.told += 1 }
        defer { remove() }
        let before = try fileBytes(folder, "Secret.md")

        await LockTesting.$hybridUnavailable.withValue(true) {
            await #expect(throws: NoteLockFailure.hybridUnsupported) { try await session.lockNote("Secret.md") }
        }
        #expect(calls.told == 0, "the observers (agent history) are not told to protect anything")
        #expect(try fileBytes(folder, "Secret.md") == before)
        #expect(!folder.exists("Secret.md.n62lock"))
        #expect(session.openNote?.path == "Secret.md", "the open note stays open")
        #expect(session.locks.state == .unlocked)
    }

    @Test func lockingAFolderDoesNotMarkItAndDoesNotTouchTheNotes() async throws {
        let folder = try lockNotesFolder()
        let session = try await hybridSession(folder)
        defer { session.stop() }
        let calls = Calls()
        let remove = session.observeProtection { _ in calls.told += 1 }
        defer { remove() }

        await LockTesting.$hybridUnavailable.withValue(true) {
            await #expect(throws: NoteLockFailure.hybridUnsupported) { _ = try await session.lockFolder("Private") }
        }
        #expect(calls.told == 0)
        #expect(LockedFolderStorage(vaultRoot: folder.url).paths().isEmpty, "no mark: new notes stay plain")
        #expect(folder.exists("Private/One.md"))
        #expect(!folder.exists("Private/One.md.n62lock"))
        #expect(folder.exists("Private/Deep/Two.md"))
    }

    @Test func unlockingForGoodRefusesBeforeTheMarkIsRemovedOrTheNoteClosed() async throws {
        let folder = try lockNotesFolder()
        let session = try await hybridSession(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        try await session.locks.unlock(password: "pw")
        session.open("Private/One.md.n62lock")
        let locked = try fileBytes(folder, "Private/One.md.n62lock")

        await LockTesting.$hybridUnavailable.withValue(true) {
            await #expect(throws: NoteLockFailure.hybridUnsupported) {
                _ = try await session.unlockFolderPermanently("Private")
            }
            await #expect(throws: NoteLockFailure.hybridUnsupported) {
                try await session.unlockNotePermanently("Private/One.md.n62lock")
            }
        }
        #expect(LockedFolderStorage(vaultRoot: folder.url).paths() == ["Private"], "the mark stays")
        #expect(try fileBytes(folder, "Private/One.md.n62lock") == locked)
        #expect(!folder.exists("Private/One.md"))
    }

    @Test func aNewNoteInALockedFolderIsNeverWrittenPlainOrWithAnUnusableKey() async throws {
        let folder = try lockNotesFolder()
        let session = try await hybridSession(folder)
        defer { session.stop() }
        _ = try await session.lockFolder("Private")
        let usable = session.keyForNewNote(in: "Private")
        #expect(usable??.suite == .hybrid)
        #expect(session.keyForNewNote(in: "Public")! == nil, "a plain folder needs no key")

        await LockTesting.$hybridUnavailable.withValue(true) {
            // `nil`: the folder is locked and its key cannot be used here, so nothing is written (not as plain text either).
            #expect(session.keyForNewNote(in: "Private") == nil)
        }
    }

    @Test func touchIDRefusesWithoutForgettingTheCachedKey() async throws {
        let folder = try lockNotesFolder()
        let store = MemoryKeyStore()
        let session = try await hybridSession(folder, store: store)
        defer { session.stop() }
        let kid = try session.locks.publicKey().kid
        #expect(await store.has(kid))
        session.lockNotes()

        await LockTesting.$hybridUnavailable.withValue(true) {
            await #expect(throws: LockModelError.hybridUnsupported) { try await session.locks.unlockWithBiometrics() }
        }
        #expect(session.locks.state == .locked)
        #expect(await store.has(kid), "a pair this system cannot use is not a stale cache item")
        try await session.locks.unlockWithBiometrics()
        #expect(session.locks.state == .unlocked)
    }
}

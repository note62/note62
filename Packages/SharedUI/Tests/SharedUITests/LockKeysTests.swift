import Foundation
@_spi(Testing) import LockKit
import Testing
import VaultKit

@testable import SharedUI

@MainActor
@Suite struct LockKeysTests {
    // MARK: - Keys

    @Test func setUpUnlockAndLock() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        #expect(session.locks.state == .notConfigured)

        let recovery = try await session.locks.setUp(password: "pw-1", withRecovery: true)
        #expect(recovery?.words.count == 24)
        #expect(session.locks.state == .unlocked)
        #expect(session.locks.hasRecoveryKey)
        #expect(folder.exists(".note62/locked.json"))

        #expect(session.lockNotes())
        #expect(session.locks.state == .locked)
        await #expect(throws: LockModelError.wrongPassword) { try await session.locks.unlock(password: "nope") }
        #expect(session.locks.state == .locked)
        try await session.locks.unlock(password: "pw-1")
        #expect(session.locks.state == .unlocked)
        await #expect(throws: LockModelError.emptyPassword) { try await session.locks.unlock(password: "") }
    }

    @Test func setUpWithoutRecoveryKey() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        let recovery = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(recovery == nil)
        #expect(!session.locks.hasRecoveryKey)
    }

    @Test func keysCreatedByTheCLIInTheMeantimeAreNotReplaced() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        // `n62 lock` sets the keys up after the window was opened.
        let storage = LockKeyStorage(vaultRoot: folder.url)
        let pair = try LockKeyFile.create(
            password: "cli", suite: .classical,
            kdf: KDFParameters.argon2id(timeCost: 1, memoryKiB: 8, parallelism: 1, salt: Data(repeating: 1, count: 16)),
            policy: .testing)
        try storage.save(pair.file)
        try storage.save(try LockedIndex(primaryKid: pair.file.kid))

        await #expect(throws: LockModelError.alreadyConfigured) {
            try await session.locks.setUp(password: "app", withRecovery: false)
        }
        #expect(try storage.loadKeyFiles().map(\.kid) == [pair.file.kid])
        #expect(session.locks.state == .locked)
        try await session.locks.unlock(password: "cli")
        #expect(session.locks.state == .unlocked)
    }

    @Test func setUpWaitsForTheLockFileOfTheCLI() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        let root = folder.url
        let acquired = Flag()
        let written = Flag()
        // Another process holds `.note62/locked.json.lock` and writes its keys before it lets go.
        // On a dispatch queue, not in the task pool: the holder blocks its thread while it keeps the lock.
        let holder = Task { () throws -> String in
            try await OffMain.job { () throws -> String in
                try KeySetupLock.withLock(vaultRoot: root) {
                    acquired.set()
                    Thread.sleep(forTimeInterval: 0.5)
                    let storage = LockKeyStorage(vaultRoot: root)
                    let pair = try LockKeyFile.create(
                        password: "cli", suite: .classical,
                        kdf: KDFParameters.argon2id(
                            timeCost: 1, memoryKiB: 8, parallelism: 1, salt: Data(repeating: 1, count: 16)),
                        policy: .testing)
                    try storage.save(pair.file)
                    try storage.save(try LockedIndex(primaryKid: pair.file.kid))
                    written.set()
                    return pair.file.kid
                }
            }.value
        }
        #expect(await eventually { acquired.isSet })
        await #expect(throws: LockModelError.alreadyConfigured) {
            try await session.locks.setUp(password: "app", withRecovery: false)
        }
        #expect(written.isSet, "set-up must wait for the lock file: the keys of the other writer were there first")
        let kid = try await holder.value
        #expect(try LockKeyStorage(vaultRoot: root).loadKeyFiles().map(\.kid) == [kid])
        #expect(folder.exists(".note62/locked.json.lock"))
    }

    @Test func recoveryKeyUnlocksAndResetsThePassword() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        let phrase = try #require(try await session.locks.setUp(password: "old", withRecovery: true)).phrase
        session.lockNotes()

        await #expect(throws: LockModelError.invalidRecoveryKey) {
            try await session.locks.unlock(recoveryPhrase: "not a phrase")
        }
        try await session.locks.unlock(recoveryPhrase: phrase)
        #expect(session.locks.state == .unlocked)
        session.lockNotes()

        try await session.locks.resetPassword(recoveryPhrase: phrase, newPassword: "new")
        #expect(session.locks.state == .unlocked)
        session.lockNotes()
        await #expect(throws: LockModelError.wrongPassword) { try await session.locks.unlock(password: "old") }
        try await session.locks.unlock(password: "new")
        #expect(session.locks.state == .unlocked)
    }

    @Test func recoveryKeyCanBeAddedLater() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        let recovery = try session.locks.addRecoveryKey()
        #expect(session.locks.hasRecoveryKey)
        session.lockNotes()
        try await session.locks.unlock(recoveryPhrase: recovery.phrase)
        #expect(session.locks.state == .unlocked)
    }

    // MARK: - Touch ID (the device key store)

    @Test func biometricUnlockUsesTheStoredKey() async throws {
        let folder = try lockNotesFolder()
        let store = MemoryKeyStore()
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        defer { session.stop() }
        #expect(session.locks.biometricsAvailable)
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(await store.has(try session.locks.publicKey().kid))
        session.lockNotes()
        try await session.locks.unlockWithBiometrics()
        #expect(session.locks.state == .unlocked)

        // The biometry set changed: the Keychain forgets the item, the password is needed.
        session.lockNotes()
        await store.invalidate()
        await #expect(throws: LockModelError.biometricsUnavailable) { try await session.locks.unlockWithBiometrics() }
        #expect(session.locks.state == .locked)
        try await session.locks.unlock(password: "pw")
        #expect(await store.has(try session.locks.publicKey().kid), "a password unlock stores the key again")
    }

    @Test func anUnlockThatIsStillRunningWhenTheNotesLockDoesNotUnlockThem() async throws {
        let folder = try lockNotesFolder()
        let store = GatedKeyStore()
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        session.lockNotes()
        await store.holdLoads()
        let model = session.locks
        let unlocking = Task { @MainActor in try await model.unlockWithBiometrics() }
        for _ in 0..<300 where !(await store.isWaiting) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await store.isWaiting)
        // The screen locks while the unlock is going on.
        session.lockNotes()
        await store.release()
        await #expect(throws: LockModelError.interrupted) { try await unlocking.value }
        #expect(session.locks.state == .locked)
    }

    @Test func lockingRunsTheCloseOfTheOpenNoteEvenWhenTheStateIsAlreadyLocked() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        // The key files were read again and the state fell to locked while a note is still on the screen.
        session.locks.refresh()
        var called = false
        session.locks.willLock = {
            called = true
            return true
        }
        #expect(session.locks.lock())
        #expect(called)
    }

    @Test func aFailingKeychainLeavesThePasswordWorking() async throws {
        let folder = try lockNotesFolder()
        let store = MemoryKeyStore()
        await store.setFailsToStore(true)
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(session.locks.deviceKeyStoreFailed)
        session.lockNotes()
        await #expect(throws: LockModelError.biometricsUnavailable) { try await session.locks.unlockWithBiometrics() }
        try await session.locks.unlock(password: "pw")
        #expect(session.locks.state == .unlocked)
    }

    @Test func withoutBiometricsNothingIsStored() async throws {
        let folder = try lockNotesFolder()
        let store = MemoryKeyStore()
        let session = try await makeLockSession(folder, services: lockServices(store: store, biometrics: false))
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        #expect(!session.locks.biometricsAvailable)
        #expect(!(await store.has(try session.locks.publicKey().kid)))
        session.lockNotes()
        await #expect(throws: LockModelError.biometricsUnavailable) { try await session.locks.unlockWithBiometrics() }
    }

}

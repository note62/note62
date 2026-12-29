import Foundation
@_spi(Testing) import LockKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// Changing the password of the protected notes (#1495, docs/16).
@MainActor
@Suite struct ChangeLockPasswordTests {
    private func filled(_ locks: VaultLockModel, _ current: String, _ new: String) -> ChangeLockPasswordModel {
        let model = ChangeLockPasswordModel(locks: locks)
        fill(model, current, new)
        return model
    }

    private func fill(
        _ model: ChangeLockPasswordModel, _ current: String, _ new: String, _ repeated: String? = nil
    ) {
        model.current = current
        model.new = new
        model.repeated = repeated ?? new
    }

    private func keyBytes(_ folder: TempFolder) throws -> Data {
        let file = try #require(try LockKeyStorage(vaultRoot: folder.url).loadKeyFiles().first)
        return try fileBytes(folder, ".note62/lock-keys/\(file.kid).json")
    }

    @Test func theNewPasswordOpensTheNotesAndNothingIsEncryptedAgain() async throws {
        let folder = try lockNotesFolder()
        let store = MemoryKeyStore()
        let session = try await makeLockSession(folder, services: lockServices(store: store))
        defer { session.stop() }
        let locks = session.locks
        let phrase = try #require(try await locks.setUp(password: "old", withRecovery: true)).phrase
        try await session.lockNote("Secret.md")
        let note = try fileBytes(folder, "Secret.md.n62lock")
        session.lockNotes()

        #expect(await filled(locks, "old", "new").save())
        #expect(locks.state == .locked, "changing the password unlocks nothing")
        #expect(try fileBytes(folder, "Secret.md.n62lock") == note)

        await #expect(throws: LockModelError.wrongPassword) { try await locks.unlock(password: "old") }
        try await locks.unlock(password: "new")
        session.lockNotes()
        try await locks.unlock(recoveryPhrase: phrase)
        session.lockNotes()
        try await locks.unlockWithBiometrics()
        #expect(locks.state == .unlocked)

        // With the notes unlocked they stay so.
        #expect(await filled(locks, "new", "newer").save())
        #expect(locks.state == .unlocked)
    }

    @Test func aWrongPasswordAndDifferentNewOnesAreSaidInTheDialog() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "old", withRecovery: false)
        let before = try keyBytes(folder)

        let model = filled(session.locks, "nope", "new")
        #expect(await model.save() == false)
        #expect(model.error == LockText.message(LockModelError.wrongPassword))
        fill(model, "old", "new", "other")
        #expect(await model.save() == false)
        #expect(model.error == "The passwords differ.")
        fill(model, "old", "", "")
        #expect(!model.canSave)
        #expect(try keyBytes(folder) == before)
        fill(model, "old", "new")
        #expect(await model.save())
        #expect(model.error == nil && model.current.isEmpty && model.new.isEmpty && model.repeated.isEmpty)
    }

    @Test func aFailedWriteLeavesTheOldPassword() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "old", withRecovery: false)
        session.lockNotes()
        let before = try keyBytes(folder)
        let keys = folder.url.appendingPathComponent(".note62/lock-keys").path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: keys)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: keys) }

        let model = filled(session.locks, "old", "new")
        #expect(await model.save() == false)
        #expect(model.error != nil)
        #expect(try keyBytes(folder) == before)
        // An unfinished temporary file, as a crash before the rename leaves it, harms nothing.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: keys)
        try folder.write(".note62/lock-keys/.crash.tmp", "{\"half\":")
        try await session.locks.unlock(password: "old")
        #expect(await filled(session.locks, "old", "new").save())
    }

    @Test func aChangeMadeElsewhereWhileTheDialogIsOpenIsSaidAndKept() async throws {
        let folder = try lockNotesFolder()
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        _ = try await session.locks.setUp(password: "old", withRecovery: false)
        let model = filled(session.locks, "old", "mine")

        // Another device: its file came with the synchronization.
        try await session.locks.changePassword(from: "old", to: "theirs")
        let theirs = try keyBytes(folder)
        #expect(await model.save() == false)
        #expect(model.error == LockText.message(LockModelError.changedElsewhere))
        #expect(model.current.isEmpty)
        #expect(try keyBytes(folder) == theirs)

        // Told once: the old password is just wrong now, the valid one changes it.
        fill(model, "old", "mine")
        #expect(await model.save() == false)
        #expect(model.error == LockText.message(LockModelError.wrongPassword))
        fill(model, "theirs", "mine")
        #expect(await model.save())
        session.lockNotes()
        try await session.locks.unlock(password: "mine")
    }

    @Test func twoDevicesChangeThePasswordAndTheSecondOneIsTold() async throws {
        let mac = try await Rig()
        let macLocks = VaultLockModel(vaultRoot: mac.folder.url, services: lockServices())
        _ = try await macLocks.setUp(password: "old", withRecovery: false)
        let phone = try await Rig()
        let server = mac.backend.server
        let macSync = service(of: mac, server: server)
        let phoneSync = service(of: phone, server: server)
        defer {
            macSync.stop()
            phoneSync.stop()
        }
        macSync.start()
        #expect(await eventually { macSync.indicator == .synced })
        phoneSync.start()
        #expect(await eventually { phoneSync.indicator == .synced })
        let phoneLocks = VaultLockModel(vaultRoot: phone.folder.url, services: lockServices())
        try await phoneLocks.unlock(password: "old")

        try await macLocks.changePassword(from: "old", to: "mac")
        try await phoneLocks.changePassword(from: "old", to: "phone")
        await macSync.syncNow()
        #expect(!macSync.lockKeyReplaced)
        await phoneSync.syncNow()
        #expect(phoneSync.lockKeyReplaced)
        phoneLocks.lock()
        await #expect(throws: LockModelError.wrongPassword) { try await phoneLocks.unlock(password: "phone") }
        try await phoneLocks.unlock(password: "mac")

        // Told: not said again, and the password is changed on the phone after all.
        await phoneSync.dismissLockKeyReplaced().value
        #expect(await phoneSync.engine?.lockKeyWasReplaced == false)
        try await phoneLocks.changePassword(from: "mac", to: "phone")
        await phoneSync.syncNow()
        await macSync.syncNow()
        #expect(!phoneSync.lockKeyReplaced && !macSync.lockKeyReplaced)
        macLocks.lock()
        try await macLocks.unlock(password: "phone")
    }

    private func service(of rig: Rig, server: InMemoryRemoteServer) -> SyncService {
        var backend = MemorySyncBackend(server: server)
        backend.lockSupport = { LiveSyncBackend.lockSupport(for: $0) }
        return SyncService(
            vault: rig.vault,
            services: SyncServices(
                accounts: rig.stores, credentials: rig.stores, backend: backend, keys: InMemoryVaultKeyStore(),
                schedule: fastSchedule))
    }
}

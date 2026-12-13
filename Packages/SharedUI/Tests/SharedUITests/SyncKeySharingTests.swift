import Foundation
import SyncKit
import Testing

@testable import SharedUI

/// Sharing of the vault key through iCloud Keychain (ADR 0007): off by default, a switch that adds and removes the
/// synchronized copy, a second device that joins without the password, and the refusals. The Keychain is a fake.
@MainActor
@Suite struct SyncKeySharingTests {
    /// The first device with its encryption set up on an empty server, and the iCloud Keychain it shares.
    @MainActor private struct Devices {
        let server = InMemoryRemoteServer()
        let iCloud = FakeICloudKeychain()
        let first: EncryptionClient

        init() async throws {
            first = try EncryptionClient(server: server, keys: SharingKeyStore(iCloud: iCloud))
            _ = try await first.setUpEncryption()
        }

        func another() throws -> EncryptionClient {
            try EncryptionClient(server: server, keys: SharingKeyStore(iCloud: iCloud))
        }
    }

    @Test func theSharingIsOffByDefaultAndNothingGoesToICloud() async throws {
        let devices = try await Devices()
        await devices.first.model.refreshKeySharing()
        #expect(devices.first.model.keySharing == .off)
        #expect(await devices.iCloud.vaultIDs.isEmpty)
        // Without sharing, another device needs the password.
        let second = try devices.another()
        await second.begin()
        await second.model.setEnabled(true)
        #expect(second.model.encryptionStep == .needsPassword)
        #expect(!(await second.keyIsStored()))
    }

    @Test func turningItOnAddsASharedCopyAndKeepsTheKeyOfThisDevice() async throws {
        let devices = try await Devices()
        let model = devices.first.model
        await model.refreshKeySharing()
        await model.setKeySharing(true)
        #expect(model.setupError == nil)
        #expect(model.keySharing == .on)
        let ids = await devices.iCloud.vaultIDs
        #expect(ids.count == 1)
        let local = try #require(try await devices.first.storedKey())
        #expect(await devices.iCloud.rawKey(ids[0]) == local.exportedBytes())
        // A fresh form reads the same state.
        let restarted = devices.first.restarted()
        await restarted.model.refreshKeySharing()
        #expect(restarted.model.keySharing == .on)
    }

    @Test func aSecondDeviceJoinsWithoutThePasswordAndSynchronizes() async throws {
        let devices = try await Devices()
        try devices.first.folder.write("Note.md", "# Note\n")
        await devices.first.model.setKeySharing(true)
        devices.first.service.start()
        await devices.first.service.syncNow()

        let second = try devices.another()
        second.service.start()
        await second.begin()
        await second.model.setEnabled(true)
        #expect(second.model.setupError == nil)
        #expect(second.model.encryptionStep == .idle)
        #expect(second.service.isEnabled && second.service.isEncrypted)
        #expect(await second.keyIsStored())
        await second.service.syncNow()
        #expect(second.service.failure == nil)
        #expect(second.text("Note.md") == "# Note\n")
    }

    @Test func turningItOffRemovesTheSharedCopyAndANewDeviceNeedsThePasswordAgain() async throws {
        let devices = try await Devices()
        let model = devices.first.model
        await model.setKeySharing(true)
        await model.setKeySharing(false)
        #expect(model.setupError == nil)
        #expect(model.keySharing == .off)
        #expect(await devices.iCloud.vaultIDs.isEmpty)
        #expect(await devices.first.keyIsStored())

        let second = try devices.another()
        await second.begin()
        await second.model.setEnabled(true)
        #expect(second.model.encryptionStep == .needsPassword)
    }

    @Test func turningItOffKeepsTheKeyOnADeviceThatHadOnlyTheSharedCopy() async throws {
        let devices = try await Devices()
        await devices.first.model.setKeySharing(true)
        try await devices.first.keys.removeKey(account: devices.first.vault.id.uuidString.lowercased())
        #expect(!(await devices.first.keyIsStored()))
        await devices.first.model.setKeySharing(false)
        #expect(await devices.iCloud.vaultIDs.isEmpty)
        #expect(await devices.first.keyIsStored())
    }

    @Test func turningItOffReplacesAStaleKeyOfThisDeviceWithTheSharedOne() async throws {
        let devices = try await Devices()
        await devices.first.model.setKeySharing(true)
        let id = try #require(await devices.iCloud.vaultIDs.first)
        let working = try #require(await devices.iCloud.rawKey(id))
        // The key this device holds belongs to a vault that is gone from the server.
        let account = devices.first.vault.id.uuidString.lowercased()
        try await devices.first.keys.saveKey(try VaultKey.generate(), account: account)
        await devices.first.model.setKeySharing(false)
        #expect(devices.first.model.setupError == nil)
        #expect(await devices.iCloud.vaultIDs.isEmpty)
        #expect(try await devices.first.storedKey()?.exportedBytes() == working)
    }

    @Test func theStateIsReadAgainAfterTheSharedCopyChangedElsewhere() async throws {
        let devices = try await Devices()
        let model = devices.first.model
        await model.setKeySharing(true)
        let id = try #require(await devices.iCloud.vaultIDs.first)
        try await SharingKeyStore(iCloud: devices.iCloud).removeSharedKey(vaultID: id)
        await model.refreshKeySharing()
        #expect(model.keySharing == .off)
    }

    @Test func anUnconfirmedRecoveryKeyBlocksTheSharingAndAsksTheQuestion() async throws {
        let devices = try await Devices()
        _ = try await devices.first.service.renewRecoveryKey()
        let model = devices.first.model
        await model.refreshKeySharing()
        await model.setKeySharing(true)
        #expect(model.setupError == .encryption(.recoveryKeyNotConfirmed))
        #expect(model.keySharing == .off)
        #expect(model.encryptionStep == .recoveryKeyUnconfirmed)
        #expect(await devices.iCloud.vaultIDs.isEmpty)
    }

    @Test func aKeychainThatRefusesTheWriteLeavesTheSharingOff() async throws {
        let devices = try await Devices()
        await devices.iCloud.refuseWrites(true)
        let model = devices.first.model
        await model.refreshKeySharing()
        await model.setKeySharing(true)
        #expect(model.setupError == .keychain("write refused"))
        #expect(model.keySharing == .off)
        #expect(await devices.iCloud.vaultIDs.isEmpty)
        #expect(await devices.first.keyIsStored())
    }

    @Test func aKeychainThatRefusesTheRemovalLeavesTheSharingOn() async throws {
        let devices = try await Devices()
        let model = devices.first.model
        await model.setKeySharing(true)
        await devices.iCloud.refuseRemoval(true)
        await model.setKeySharing(false)
        #expect(model.setupError == .keychain("removal refused"))
        #expect(model.keySharing == .on)
        #expect(await devices.iCloud.vaultIDs.count == 1)
        // Once the Keychain works again, the same action succeeds.
        await devices.iCloud.refuseRemoval(false)
        await model.setKeySharing(false)
        #expect(model.setupError == nil)
        #expect(model.keySharing == .off)
    }

    @Test func aSharedKeyThatDoesNotFitTheVaultIsNotUsed() async throws {
        let devices = try await Devices()
        await devices.first.model.setKeySharing(true)
        let id = try #require(await devices.iCloud.vaultIDs.first)
        await devices.iCloud.put(try VaultKey.generate(), vaultID: id)

        let second = try devices.another()
        await second.begin()
        await second.model.setEnabled(true)
        #expect(second.model.encryptionStep == .needsPassword)
        #expect(!(await second.keyIsStored()))
        // The password still opens the vault.
        second.model.encryptionPassword = testVaultPassword
        await second.model.unlock()
        #expect(second.model.setupError == nil)
        #expect(await second.keyIsStored())
    }

    @Test func aSharedCopyThatCannotBeReadFallsBackToThePassword() async throws {
        let devices = try await Devices()
        await devices.first.model.setKeySharing(true)
        await devices.iCloud.refuseReads(true)

        let second = try devices.another()
        await second.begin()
        await second.model.setEnabled(true)
        #expect(second.model.encryptionStep == .needsPassword)
        #expect(!(await second.keyIsStored()))
    }

    @Test func aKeyStoreThatCannotShareOffersNoSwitch() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server)
        _ = try await client.setUpEncryption()
        await client.model.refreshKeySharing()
        #expect(client.model.keySharing == .unavailable)
        await client.model.setKeySharing(true)
        #expect(client.model.keySharing == .unavailable)
    }

    @Test func anAccountThatIsNotEncryptedOffersNoSwitch() async throws {
        let devices = try await Devices()
        let second = try devices.another()
        await second.begin()
        await second.model.refreshKeySharing()
        #expect(second.model.keySharing == .unavailable)
    }
}

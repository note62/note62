import Foundation
import LockKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// The cases a review of the set-up of the encryption found: what must not be silently ignored, lost or stuck.
@MainActor
@Suite struct SyncEncryptionReviewTests {
    @Test func encryptionIsNotSetUpWhileAPlainSynchronizationRuns() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": "# A\n"])
        client.service.start()
        await client.begin()
        await client.model.setEnabled(true)
        #expect(client.service.isEnabled)
        await client.service.syncNow()
        let before = await server.snapshot

        // "Encrypt" with a new address, then "Apply Changes": refused, nothing is saved, nothing is uploaded.
        client.typeNewPassword()
        client.model.webDAVURL = "https://example.test/new/"
        await client.model.apply()
        #expect(client.model.setupError == .encryption(.turnOffFirst))
        #expect(client.service.account.webDAVURL == "https://example.test/dav/")
        #expect(!client.service.isEncrypted)
        // The switch says the same.
        await client.model.setEnabled(true)
        #expect(client.model.setupError == .encryption(.turnOffFirst))
        #expect(client.service.account.webDAVURL == "https://example.test/dav/")
        #expect(await server.snapshot == before)
    }

    @Test func aPlainAccountIsSwitchedOnEvenWhenTheServerCannotBeAsked() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": "# A\n"])
        client.backend.adapterHooks.setFault { operation, _ in operation == "list" ? .networkBefore : nil }
        await client.begin()
        await client.model.setEnabled(true)
        // As it always was: on, and the runs try again by themselves.
        #expect(client.service.isEnabled)

        // An encrypted set-up stays off until the state of the server is known: nothing is uploaded before.
        let encrypted = try EncryptionClient(server: server, files: ["A.md": "# A\n"])
        encrypted.backend.adapterHooks.setFault { operation, _ in operation == "list" ? .networkBefore : nil }
        await encrypted.begin()
        encrypted.typeNewPassword()
        await encrypted.model.setEnabled(true)
        #expect(!encrypted.service.isEnabled)
        #expect(encrypted.model.setupError != nil)
        #expect(await server.paths().isEmpty)
    }

    @Test func aRefusingKeychainDoesNotLoseTheRecoveryKey() async throws {
        let server = InMemoryRemoteServer()
        let keys = RefusingKeyStore()
        let client = try EncryptionClient(server: server, files: ["A.md": "# A\n"], keys: keys)
        await client.begin()
        client.typeNewPassword()
        await client.model.setEnabled(true)
        // The header is on the server, the key never reached the Keychain, nobody saw a recovery key.
        #expect(await server.paths() == ["n62-vault.json"])
        #expect(!client.service.isEnabled)
        #expect(client.service.account.recoveryKeyPending)
        guard case .keychain? = client.model.setupError else { throw EncryptionSetupFailure() }

        // The next attempt finds the vault, opens it with the password, and shows a new recovery key first.
        await keys.allowWrites()
        await client.model.setEnabled(true)
        guard case .recoveryKey = client.model.encryptionStep else { throw EncryptionSetupFailure() }
        #expect(!client.service.isEnabled)
        await client.model.confirmRecoveryKeySaved()
        #expect(client.service.isEnabled)
        #expect(!client.service.account.recoveryKeyPending)
    }

    @Test func aRecoveryKeyThatWasNeverConfirmedIsShownAgainAfterARestart() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": "# A\n"])
        await client.begin()
        client.typeNewPassword()
        await client.model.setEnabled(true)
        guard case .recoveryKey(let shown) = client.model.encryptionStep else { throw EncryptionSetupFailure() }
        // The window is closed here: nothing was confirmed, the synchronization is off.
        let (service, model) = client.restarted()
        service.start()
        await model.load()
        #expect(service.account.recoveryKeyPending && !service.isEnabled)
        await model.setEnabled(true)
        guard case .recoveryKey(let renewed) = model.encryptionStep else { throw EncryptionSetupFailure() }
        #expect(renewed != shown)
        #expect(!service.isEnabled)
        await model.confirmRecoveryKeySaved()
        #expect(service.isEnabled && !service.account.recoveryKeyPending)
        service.stop()
    }

    /// An encrypted account whose server has no vault (the address changed): the key of the old one is gone.
    private func encryptedAccountOnEmptyServer(enabled: Bool) async throws -> EncryptionClient {
        let client = try EncryptionClient(server: InMemoryRemoteServer(), files: ["A.md": "# A\n"])
        var account = SyncAccount(
            kind: .webDAV, isEnabled: false, webDAVURL: "https://example.test/dav/", isEncrypted: true)
        account = try await client.backend.probe(account, secret: testSecret)
        account.isEnabled = enabled
        try client.service.accounts.save(account, vault: client.vault.id)
        try await client.stores.setSecret(testSecret, for: client.vault.id)
        return client
    }

    @Test func anEncryptedAccountOnAnEmptyServerCanSetUpANewVault() async throws {
        let client = try await encryptedAccountOnEmptyServer(enabled: false)
        let (service, model) = client.restarted()
        service.start()
        await model.load()
        await model.setEnabled(true)
        #expect(model.encryptionStep == .needsNewVault)
        #expect(model.setupError == nil)
        #expect(!service.isEnabled)
        #expect(await client.backend.server.paths().isEmpty)

        model.encryptionPassword = testVaultPassword
        model.encryptionPasswordRepeat = testVaultPassword
        model.understandsPasswordLoss = true
        await model.createVault()
        guard case .recoveryKey = model.encryptionStep else { throw EncryptionSetupFailure() }
        await model.confirmRecoveryKeySaved()
        #expect(service.isEnabled)
        await service.syncNow()
        #expect(service.failure == nil)
        #expect(await client.backend.server.paths().count == 2)
        service.stop()
    }

    @Test func aPasswordForAServerWithoutAVaultOffersANewVault() async throws {
        let client = try await encryptedAccountOnEmptyServer(enabled: true)
        let (service, model) = client.restarted()
        service.start()
        await service.syncNow()
        #expect(service.failure?.kind == .passwordRequired)
        await model.load()
        model.encryptionPassword = testVaultPassword
        await model.unlock()
        #expect(model.encryptionStep == .needsNewVault)
        #expect(model.setupError == nil)
        #expect(await client.backend.server.paths().isEmpty)
        service.stop()
    }

    @Test func aVaultThatWasSetUpAgainAsksForThePasswordInsteadOfFailingForEver() async throws {
        let server = InMemoryRemoteServer()
        let first = try EncryptionClient(server: server, files: ["A.md": "# A\n"])
        first.service.start()
        _ = try await first.setUpEncryption()
        await first.service.syncNow()
        #expect(first.service.failure == nil)

        // Another Mac wipes the server and sets a new vault up (a new vault ID).
        for path in await server.paths() { await server.remove(path) }
        let second = try EncryptionClient(server: server, files: ["B.md": "# B\n"])
        _ = try await second.setUpEncryption(password: otherVaultPassword)

        await first.service.syncNow()
        #expect(first.service.failure?.kind == .passwordRequired)
        #expect(first.service.engine == nil)
        #expect(first.service.nextRun == nil)

        // The password of the new vault brings the first Mac back with a fresh engine.
        await first.model.load()
        first.model.encryptionPassword = otherVaultPassword
        await first.model.unlock()
        #expect(first.model.setupError == nil)
        await first.service.syncNow()
        #expect(first.service.failure == nil)
        first.service.stop()
    }

    @Test func aVaultThatChangedOnTheServerNeedsThePassword() {
        #expect(SyncFailure(SyncSetupError.encryption(.passwordRequired)).kind == .passwordRequired)
        #expect(SyncFailure(VaultEncryptionError.vaultChanged).kind == .passwordRequired)
        #expect(SyncFailure(VaultEncryptionError.alreadyEncrypted).kind == .passwordRequired)
        #expect(!SyncFailure(kind: .passwordRequired).retriesAutomatically)
    }
}

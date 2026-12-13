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
        // Nothing is replaced without the user: the question comes first, and the synchronization waits.
        #expect(client.model.encryptionStep == .recoveryKeyUnconfirmed)
        #expect(!client.service.isEnabled)
        await client.model.replaceUnconfirmedRecoveryKey()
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
        #expect(model.encryptionStep == .recoveryKeyUnconfirmed)
        await model.replaceUnconfirmedRecoveryKey()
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

    /// A Mac that set a vault up and lost the race for the header to another one.
    @Test func aLostRaceNeverReplacesTheRecoveryKeyOfTheWinner() async throws {
        let server = InMemoryRemoteServer()
        let winner = try EncryptionClient(server: server, files: ["A.md": "# A\n"])
        let loser = try EncryptionClient(server: server, files: ["B.md": "# B\n"])
        let winnerKey = KeyBox()
        let once = Once()
        // The winner writes its header between the check of the empty server and the write of the loser.
        loser.backend.adapterHooks.setInterleave { operation, path in
            guard operation == "write", path == "n62-vault.json", once.first() else { return }
            await winnerKey.set(try? await winner.setUpEncryption())
        }
        await loser.begin()
        loser.typeNewPassword(otherVaultPassword)
        await loser.model.setEnabled(true)
        #expect(loser.model.setupError == .encryption(.passwordRequired))
        // The flag did not stay, and the form asks for the password of the vault that is there now.
        #expect(!loser.service.account.recoveryKeyPending)
        #expect(loser.model.encryptionStep == .needsPassword)
        #expect(loser.model.encryptionPassword.isEmpty)
        let recovery = try #require(await winnerKey.value)

        // The loser joins with the winner's password: its key is not touched.
        let before = await server.snapshot
        loser.model.encryptionPassword = testVaultPassword
        await loser.model.setEnabled(true)
        #expect(loser.model.setupError == nil)
        #expect(loser.service.isEnabled && loser.service.isEncrypted)
        #expect(loser.model.encryptionStep == .idle)
        #expect(await server.snapshot == before)

        // The recovery key the winner's user wrote down still opens the vault.
        let third = try EncryptionClient(server: server)
        await third.begin()
        await third.model.apply(enable: false)
        let opened = await third.model.recover(
            phrase: recovery.phrase, newPassword: "recovered-password-vault", repeated: "recovered-password-vault")
        #expect(opened)
    }

    @Test func anUnclearFailureAsksTheUserInsteadOfReplacingTheKey() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": "# A\n"])
        // The header is written and the answer is lost: the vault may exist, nobody saw its recovery key.
        client.backend.adapterHooks.setFault { operation, path in
            operation == "write" && path == "n62-vault.json" ? .networkAfter : nil
        }
        await client.begin()
        client.typeNewPassword()
        await client.model.setEnabled(true)
        #expect(client.model.setupError != nil)
        #expect(client.service.account.recoveryKeyPending)
        client.backend.adapterHooks.setFault(nil)

        // Joining the vault with the password does not touch the header and does not turn the synchronization on.
        let before = await server.snapshot
        await client.model.setEnabled(true)
        #expect(client.model.encryptionStep == .recoveryKeyUnconfirmed)
        #expect(!client.service.isEnabled)
        #expect(await server.snapshot == before)
        await #expect(throws: SyncSetupError.encryption(.recoveryKeyNotConfirmed)) {
            try await client.service.setEnabled(true)
        }
        // The user has the key: nothing changes on the server, the synchronization goes on.
        await client.model.keepRecoveryKey()
        #expect(client.service.isEnabled && !client.service.account.recoveryKeyPending)
        #expect(await server.snapshot == before)
    }

    @Test func aRestartAfterACrashDoesNotRunBeforeTheRecoveryKeyIsDecided() async throws {
        let server = InMemoryRemoteServer()
        let keys = RefusingKeyStore()
        let client = try EncryptionClient(server: server, files: ["A.md": "# A\n"], keys: keys)
        await client.begin()
        client.typeNewPassword()
        await client.model.setEnabled(true)
        #expect(await server.paths() == ["n62-vault.json"])
        await keys.allowWrites()

        // A new start: the account is not encrypted here yet, the form is loaded again from the files.
        let (service, model) = client.restarted()
        service.start()
        await model.load()
        await model.setEnabled(true)
        #expect(model.encryptionStep == .needsPassword)
        model.encryptionPassword = testVaultPassword
        await model.unlock()
        #expect(model.encryptionStep == .recoveryKeyUnconfirmed)
        #expect(!service.isEnabled)
        #expect(service.runCount == 0)
        await model.replaceUnconfirmedRecoveryKey()
        guard case .recoveryKey = model.encryptionStep else { throw EncryptionSetupFailure() }
        await model.confirmRecoveryKeySaved()
        #expect(service.isEnabled)
        service.stop()
    }

    @Test func aStaleFlagIsDroppedWhenThereIsNoVaultAndWhenTheServerChanges() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": "# A\n"])
        // A failed set-up left the flag, and the header never got to the server.
        client.backend.adapterHooks.setFault { operation, path in
            operation == "write" && path == "n62-vault.json" ? .networkBefore : nil
        }
        await client.begin()
        client.typeNewPassword()
        await client.model.setEnabled(true)
        #expect(client.service.account.recoveryKeyPending)
        client.backend.adapterHooks.setFault(nil)
        #expect(await server.paths().isEmpty)
        // Plain synchronization on the empty server: the leftover flag does not hold it.
        client.model.encryptServer = false
        await client.model.setEnabled(true)
        #expect(!client.service.account.recoveryKeyPending)
        #expect(client.service.isEnabled && !client.service.isEncrypted)

        // And another address never inherits a flag of the old vault.
        let other = try EncryptionClient(server: InMemoryRemoteServer(), files: ["A.md": "# A\n"])
        await other.begin()
        other.typeNewPassword()
        await other.model.setEnabled(true)
        #expect(other.service.account.recoveryKeyPending)
        other.model.webDAVURL = "https://example.test/elsewhere/"
        await other.model.apply()
        #expect(!other.service.account.recoveryKeyPending)
    }

    @Test func aVaultThatChangedOnTheServerNeedsThePassword() {
        #expect(SyncFailure(SyncSetupError.encryption(.passwordRequired)).kind == .passwordRequired)
        #expect(SyncFailure(VaultEncryptionError.vaultChanged).kind == .passwordRequired)
        #expect(SyncFailure(VaultEncryptionError.alreadyEncrypted).kind == .passwordRequired)
        #expect(!SyncFailure(kind: .passwordRequired).retriesAutomatically)
    }
}

private actor KeyBox {
    private(set) var value: RecoveryKey?
    func set(_ key: RecoveryKey?) { value = key }
}

private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func first() -> Bool {
        lock.withLock {
            defer { used = true }; return !used
        }
    }
}

extension SyncEncryptionReviewTests {
    @Test func aRefusedActionOpensTheQuestionAboutTheKeyAndTheQuestionCanBeAskedAgain() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": "# A\n"])
        client.service.start()
        _ = try await client.setUpEncryption()
        // A new key is made, the window is closed before it is confirmed: the synchronization keeps running.
        await client.model.renewRecoveryKey()
        #expect(client.service.account.recoveryKeyPending && client.service.isEnabled)

        let (service, model) = client.restarted()
        service.start()
        await model.load()
        #expect(model.encryptionStep == .idle)
        // A later "Apply Changes" is refused, and the refusal brings the question up.
        await model.apply()
        #expect(model.setupError == .encryption(.recoveryKeyNotConfirmed))
        #expect(model.encryptionStep == .recoveryKeyUnconfirmed)

        // Closed without an answer: gone from the screen, but the row asks again.
        model.dismissRecoveryKeyQuestion()
        #expect(model.encryptionStep == .idle)
        #expect(service.account.recoveryKeyPending)
        model.askAboutRecoveryKey()
        #expect(model.encryptionStep == .recoveryKeyUnconfirmed)

        // The answer works after the question was closed (the alert closes before its action runs).
        model.dismissRecoveryKeyQuestion()
        await model.keepRecoveryKey()
        #expect(!service.account.recoveryKeyPending && model.encryptionStep == .idle)
        #expect(service.isEnabled)
        await model.apply()
        #expect(model.setupError == nil)
        service.stop()
    }
}

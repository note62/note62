import Foundation
import LockKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

private final class WriteCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.withLock {
            value += 1; return value
        }
    }
}

/// The dialog of the conversion (issue #631): its steps, and that nothing is written before the recovery key is
/// confirmed.
@MainActor
@Suite struct SyncConversionModelTests {
    private let newAddress = "https://example.test/new/"

    private func mac(
        encrypted: Bool, old: InMemoryRemoteServer, new: InMemoryRemoteServer
    ) async throws -> EncryptionClient {
        let client = try EncryptionClient(server: old, files: ["Plan.md": "# Plan\nthe codeword is pelican\n"])
        client.backend.place(new, at: newAddress)
        client.service.start()
        if encrypted {
            _ = try await client.setUpEncryption()
        } else {
            await client.begin()
            await client.model.setEnabled(true)
        }
        await client.service.syncNow()
        return client
    }

    private func encryptModel(_ client: EncryptionClient) -> SyncConversionModel {
        let model = SyncConversionModel(service: client.service, direction: .encrypt)
        model.webDAVURL = newAddress
        model.vaultPassword = testVaultPassword
        model.vaultPasswordRepeat = testVaultPassword
        model.acknowledged = true
        return model
    }

    @Test func theRecoveryKeyIsShownBeforeAnythingIsWrittenAndTheConfirmationConverts() async throws {
        let new = InMemoryRemoteServer()
        let client = try await mac(encrypted: false, old: InMemoryRemoteServer(), new: new)
        let model = encryptModel(client)
        #expect(model.canSubmit && model.blocker == nil)

        await model.submit()
        guard case .recoveryKey(let recovery) = model.step else {
            Issue.record("expected the recovery key, got \(model.step)")
            return
        }
        #expect(recovery.words.count == 24)
        #expect(await new.paths().isEmpty)
        #expect(!client.service.account.isEncrypted)

        await model.confirmRecoveryKeySaved()
        guard case .done(let result) = model.step else {
            Issue.record("expected done, got \(model.step) \(String(describing: model.problem))")
            return
        }
        #expect(result.direction == .encrypt)
        #expect(client.service.account.isEncrypted && client.service.account.webDAVURL == newAddress)
        #expect(model.vaultPassword.isEmpty && model.vaultPasswordRepeat.isEmpty)
    }

    @Test func goingBackFromTheRecoveryKeyWritesNothing() async throws {
        let new = InMemoryRemoteServer()
        let client = try await mac(encrypted: false, old: InMemoryRemoteServer(), new: new)
        let model = encryptModel(client)
        await model.submit()
        model.cancel()
        #expect(model.step == .form)
        await model.confirmRecoveryKeySaved()
        #expect(model.step == .form)
        #expect(await new.paths().isEmpty)
    }

    @Test func differentPasswordsAndHalfOfTheCredentialsAreRefusedInTheForm() async throws {
        let new = InMemoryRemoteServer()
        let client = try await mac(encrypted: false, old: InMemoryRemoteServer(), new: new)
        let model = encryptModel(client)
        model.vaultPasswordRepeat = "something else entirely"
        await model.submit()
        #expect(model.setupError == .encryption(.passwordsDiffer) && model.step == .form)

        model.vaultPasswordRepeat = testVaultPassword
        model.user = "somebody"
        await model.submit()
        #expect(model.setupError == .missingCredentials && model.step == .form)
        #expect(await new.paths().isEmpty)
    }

    @Test func aWrongPasswordWhenTurningEncryptionOffChangesNothing() async throws {
        let new = InMemoryRemoteServer()
        let client = try await mac(encrypted: true, old: InMemoryRemoteServer(), new: new)
        let model = SyncConversionModel(service: client.service, direction: .decrypt)
        model.webDAVURL = newAddress
        model.vaultPassword = otherVaultPassword
        model.acknowledged = true

        await model.submit()
        #expect(model.setupError == .encryption(.wrongPassword) && model.step == .form)
        #expect(await new.paths().isEmpty)
        #expect(client.service.account.isEncrypted)
        #expect(await client.keyIsStored())
    }

    @Test func turningEncryptionOffGoesStraightToTheConversion() async throws {
        let new = InMemoryRemoteServer()
        let client = try await mac(encrypted: true, old: InMemoryRemoteServer(), new: new)
        let model = SyncConversionModel(service: client.service, direction: .decrypt)
        model.webDAVURL = newAddress
        model.vaultPassword = testVaultPassword
        model.acknowledged = true

        await model.submit()
        guard case .done(let result) = model.step else {
            Issue.record("expected done, got \(model.step) \(String(describing: model.problem))")
            return
        }
        #expect(result.direction == .decrypt)
        #expect(!client.service.account.isEncrypted && client.service.account.webDAVURL == newAddress)
    }

    @Test func aFailureBringsTheFormBackWithTheReasonAndTheOldAccount() async throws {
        let new = InMemoryRemoteServer()
        let client = try await mac(encrypted: false, old: InMemoryRemoteServer(), new: new)
        let model = encryptModel(client)
        await model.submit()
        let writes = WriteCounter()
        client.backend.adapterHooks.setFault { operation, _ in
            operation == "write" && writes.next() == 2 ? .networkBefore : nil
        }

        await model.confirmRecoveryKeySaved()
        #expect(model.step == .form)
        guard case .connection? = model.problem else {
            Issue.record("unexpected \(String(describing: model.problem))")
            return
        }
        #expect(model.leftovers == 0)
        #expect(await new.paths().isEmpty)
        #expect(!client.service.account.isEncrypted)
    }

    @Test func aSynchronizationThatIsNotUpToDateIsReportedBeforeAnythingIsTyped() async throws {
        let client = try await mac(encrypted: false, old: InMemoryRemoteServer(), new: InMemoryRemoteServer())
        await client.model.setEnabled(false)
        let model = encryptModel(client)
        #expect(model.blocker == .syncOff)
    }

    @Test func closingTheDialogWhileTurningEncryptionOffIsPreparedConvertsNothing() async throws {
        let new = InMemoryRemoteServer()
        let client = try await mac(encrypted: true, old: InMemoryRemoteServer(), new: new)
        let model = SyncConversionModel(service: client.service, direction: .decrypt)
        model.webDAVURL = newAddress
        model.vaultPassword = testVaultPassword
        model.acknowledged = true
        let closed = WriteCounter()
        // The user presses Cancel while the preparation reads the server.
        client.backend.adapterHooks.setInterleave { operation, _ in
            if operation == "list", closed.next() == 1 { await MainActor.run { model.cancel() } }
        }

        await model.submit()
        client.backend.adapterHooks.setInterleave(nil)
        #expect(model.step == .form && model.problem == .cancelled)
        #expect(await new.paths().isEmpty)
        #expect(client.service.account.isEncrypted && client.service.account.webDAVURL != newAddress)
        #expect(await client.keyIsStored())
    }
}

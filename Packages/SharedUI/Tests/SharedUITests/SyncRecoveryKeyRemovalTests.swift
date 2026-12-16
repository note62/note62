import Foundation
import LockKit
import SyncKit
import Testing
import VaultKit

@testable import SharedUI

/// Taking the recovery key away without a replacement (issue 304): only the password opens the vault afterwards.
@MainActor
@Suite struct SyncRecoveryKeyRemovalTests {
    private let plan = "# Plan\nthe codeword is pelican\n"

    @Test func theRecoveryKeyIsRemovedAndTheOldWordsOpenNothing() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        client.service.start()
        let recovery = try await client.setUpEncryption()
        await client.service.syncNow()
        await client.model.loadRecoveryKeyState()
        #expect(client.model.hasRecoveryKey == true)
        let dataBefore = await server.snapshot.filter { $0.key != VaultHeader.fileName }

        #expect(await client.model.removeRecoveryKey())
        #expect(client.model.hasRecoveryKey == false)
        #expect(client.model.setupError == nil)
        #expect(await server.snapshot.filter { $0.key != VaultHeader.fileName } == dataBefore)

        // The words open nothing now, another device still joins with the password, and the data are readable there.
        let other = try EncryptionClient(server: server)
        other.service.start()
        await other.begin()
        await other.model.apply(enable: false)
        #expect(
            !(await other.model.recover(
                phrase: recovery.phrase, newPassword: "recovered-password-vault", repeated: "recovered-password-vault"))
        )
        #expect(other.model.setupError == .encryption(.noRecoveryKey))
        await other.join()
        #expect(other.service.isEnabled)
        await other.service.syncNow()
        #expect(other.text("A.md") == plan)
        // The synchronization of the first device was not interrupted.
        #expect(client.service.isEnabled && client.service.failure == nil)
    }

    @Test func aNewRecoveryKeyCanBeMadeAfterwards() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        client.service.start()
        _ = try await client.setUpEncryption()
        #expect(await client.model.removeRecoveryKey())
        await client.model.renewRecoveryKey()
        guard case .recoveryKey(let renewed) = client.model.encryptionStep else { throw EncryptionSetupFailure() }
        #expect(client.model.hasRecoveryKey == true)
        await client.model.confirmRecoveryKeySaved()

        let other = try EncryptionClient(server: server)
        await other.begin()
        await other.model.apply(enable: false)
        #expect(
            await other.model.recover(
                phrase: renewed.phrase, newPassword: "recovered-password-vault", repeated: "recovered-password-vault"))
    }

    @Test func removalWithoutTheKeyOfThisDeviceChangesNothing() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        client.service.start()
        _ = try await client.setUpEncryption()
        let before = await server.snapshot
        try await client.keys.removeKey(account: client.vault.id.uuidString.lowercased())

        #expect(!(await client.model.removeRecoveryKey()))
        #expect(client.model.setupError == .encryption(.passwordRequired))
        #expect(await server.snapshot == before)
    }

    @Test func aKeyNobodyConfirmedStopsBeingAQuestionWhenItIsRemoved() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        client.service.start()
        await client.begin()
        client.typeNewPassword()
        await client.model.setEnabled(true)
        guard case .recoveryKey = client.model.encryptionStep else { throw EncryptionSetupFailure() }
        // The window was closed before the key was confirmed: the question comes up, the vault holds a key.
        let restarted = client.restarted()
        #expect(restarted.service.account.recoveryKeyPending)
        restarted.model.askAboutRecoveryKey()
        #expect(restarted.model.encryptionStep == .recoveryKeyUnconfirmed)

        #expect(await restarted.model.removeRecoveryKey())
        #expect(!restarted.service.account.recoveryKeyPending)
        #expect(restarted.model.encryptionStep == .idle)
        #expect(restarted.service.isEnabled)
    }

    @Test func aNote62dServerIsNotOfferedTheRemoval() async throws {
        let server = InMemoryRemoteServer()
        let client = try EncryptionClient(server: server, files: ["A.md": plan])
        client.service.start()
        _ = try await client.setUpEncryption()
        #expect(client.service.canRemoveRecoveryKey)
        client.service.account.webDAVProfile?.note62d = Note62dInfo(version: "1", features: [])
        #expect(!client.service.canRemoveRecoveryKey)
        let before = await server.snapshot

        #expect(!(await client.model.removeRecoveryKey()))
        #expect(await server.snapshot == before)
    }
}

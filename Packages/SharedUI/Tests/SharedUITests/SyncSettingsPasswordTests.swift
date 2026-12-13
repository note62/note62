import Foundation
import SyncKit
import Testing

@testable import SharedUI

/// The prompt for the password of an encrypted server, as both apps use it (`SyncSettingsModel.submitPassword`).
@MainActor
@Suite struct SyncSettingsPasswordTests {
    private let plan = "# Plan\n"

    @Test func thePasswordOpensTheEncryptedServerAndTheSynchronizationRuns() async throws {
        let server = InMemoryRemoteServer()
        let first = try EncryptionClient(server: server, files: ["A.md": plan])
        first.service.start()
        _ = try await first.setUpEncryption()

        let second = try EncryptionClient(server: server)
        second.service.start()
        await second.begin()
        await second.model.setEnabled(true)
        #expect(second.model.encryptionStep == .needsPassword)

        second.model.encryptionPassword = testVaultPassword
        await second.model.submitPassword()
        #expect(second.model.setupError == nil)
        #expect(second.service.isEnabled && second.service.isEncrypted)
        #expect(second.model.encryptionPassword.isEmpty)
    }

    @Test func aWrongPasswordChangesNothing() async throws {
        let server = InMemoryRemoteServer()
        let first = try EncryptionClient(server: server, files: ["A.md": plan])
        first.service.start()
        _ = try await first.setUpEncryption()

        let second = try EncryptionClient(server: server)
        second.service.start()
        await second.begin()
        await second.model.setEnabled(true)
        second.model.encryptionPassword = otherVaultPassword
        await second.model.submitPassword()
        #expect(second.model.setupError == .encryption(.wrongPassword))
        #expect(!second.service.isEncrypted)
        #expect(await second.keyIsStored() == false)
    }
}

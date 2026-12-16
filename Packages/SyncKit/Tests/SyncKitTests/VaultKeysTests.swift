import Foundation
import LockKit
import Testing

@testable import SyncKit

/// Password, recovery key, password change and key store of an encrypted vault.
@Suite struct VaultKeysTests {
    private func putFile(_ unlocked: VaultEncryption.Unlocked, _ path: String, _ text: String) async throws {
        _ = try await unlocked.adapter.write(path, data: Data(text.utf8), condition: .createOnly)
    }

    @Test func wrongPasswordIsRefusedAndNothingChanges() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        try await putFile(created, "a.md", "alpha")
        let before = await server.snapshot
        let adapter = InMemorySyncAdapter(server: server)
        await #expect(throws: VaultEncryptionError.wrongPassword) {
            try await VaultEncryption.unlock(adapter, password: "wrong", configuration: fastEncryption)
        }
        await #expect(throws: VaultEncryptionError.emptyPassword) {
            try await VaultEncryption.unlock(adapter, password: "", configuration: fastEncryption)
        }
        await #expect(throws: VaultEncryptionError.wrongPassword) {
            try await VaultEncryption.changePassword(
                on: adapter, from: "wrong", to: "new", configuration: fastEncryption)
        }
        let after = await server.snapshot
        #expect(after == before)
        let opened = try await openVault(on: server)
        let file = try await opened.adapter.read("a.md")
        #expect(file.data == Data("alpha".utf8))
    }

    @Test func passwordChangeWrapsTheSameKeyAndLeavesTheDataAlone() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        try await putFile(created, "a.md", "alpha")
        let filesBefore = await storedFiles(server)
        let headerBefore = try #require(await server.data(VaultHeader.fileName))

        let adapter = InMemorySyncAdapter(server: server)
        try await VaultEncryption.changePassword(
            on: adapter, from: testPassword, to: "new password", configuration: fastEncryption)

        let filesAfter = await storedFiles(server)
        #expect(filesAfter == filesBefore)  // not one byte of data was written again
        let headerAfter = try #require(await server.data(VaultHeader.fileName))
        #expect(headerAfter != headerBefore)
        await #expect(throws: VaultEncryptionError.wrongPassword) { try await openVault(on: server) }
        let opened = try await openVault(on: server, password: "new password")
        #expect(opened.key.exportedBytes() == created.key.exportedBytes())
        let file = try await opened.adapter.read("a.md")
        #expect(file.data == Data("alpha".utf8))
        // A device that holds the key (no password) keeps working across the change.
        let parsed = try VaultHeader.parse(headerAfter)
        #expect(parsed.matches(created.key))
        let kept = try await VaultEncryption.unlock(adapter, key: created.key, configuration: fastEncryption)
        let again = try await kept.read("a.md")
        #expect(again.data == Data("alpha".utf8))
    }

    @Test func concurrentPasswordChangeIsNotLost() async throws {
        let server = InMemoryRemoteServer()
        _ = try await createVault(on: server)
        let hooks = AdapterHooks()
        let adapter = InMemorySyncAdapter(server: server, hooks: hooks)
        let other = InMemorySyncAdapter(server: server)
        // Another device changes the password between the read of the header and the write of the new one.
        let flag = OnceFlag()
        hooks.setInterleave { operation, _ in
            guard operation == "write", flag.take() else { return }
            try? await VaultEncryption.changePassword(
                on: other, from: testPassword, to: "second", configuration: fastEncryption)
        }
        await #expect(throws: VaultEncryptionError.headerChanged) {
            try await VaultEncryption.changePassword(
                on: adapter, from: testPassword, to: "first", configuration: fastEncryption)
        }
        let opened = try await openVault(on: server, password: "second")
        _ = opened
    }

    @Test func recoveryKeyOpensTheVaultAndResetsThePassword() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let recovery = try #require(created.recoveryKey)
        try await putFile(created, "a.md", "alpha")
        let adapter = InMemorySyncAdapter(server: server)

        let phrase = recovery.phrase
        let typed = try RecoveryKey(phrase: phrase.uppercased())
        let byRecovery = try await VaultEncryption.unlock(adapter, recoveryKey: typed, configuration: fastEncryption)
        #expect(byRecovery.key.exportedBytes() == created.key.exportedBytes())

        let stranger = try RecoveryKey.generate()
        await #expect(throws: VaultEncryptionError.wrongRecoveryKey) {
            try await VaultEncryption.unlock(adapter, recoveryKey: stranger, configuration: fastEncryption)
        }
        await #expect(throws: VaultEncryptionError.wrongRecoveryKey) {
            try await VaultEncryption.resetPassword(
                on: adapter, recoveryKey: stranger, to: "x", configuration: fastEncryption)
        }

        let filesBefore = await storedFiles(server)
        try await VaultEncryption.resetPassword(
            on: adapter, recoveryKey: recovery, to: "after the loss", configuration: fastEncryption)
        let filesAfter = await storedFiles(server)
        #expect(filesAfter == filesBefore)
        let reopened = try await openVault(on: server, password: "after the loss")
        let file = try await reopened.adapter.read("a.md")
        #expect(file.data == Data("alpha".utf8))
        // The recovery key still works after the reset.
        _ = try await VaultEncryption.unlock(adapter, recoveryKey: recovery, configuration: fastEncryption)
    }

    @Test func vaultWithoutRecoveryKeyCanGetOneLater() async throws {
        let server = InMemoryRemoteServer()
        let created = try await VaultEncryption.create(
            on: InMemorySyncAdapter(server: server), password: testPassword, withRecoveryKey: false,
            configuration: fastEncryption)
        #expect(created.recoveryKey == nil)
        let adapter = InMemorySyncAdapter(server: server)
        await #expect(throws: VaultEncryptionError.noRecoveryKey) {
            try await VaultEncryption.unlock(
                adapter, recoveryKey: try RecoveryKey.generate(), configuration: fastEncryption)
        }
        let recovery = try await VaultEncryption.setRecoveryKey(
            on: adapter, key: created.key, configuration: fastEncryption)
        let opened = try await VaultEncryption.unlock(adapter, recoveryKey: recovery, configuration: fastEncryption)
        #expect(opened.key.exportedBytes() == created.key.exportedBytes())
        // The password still opens it.
        _ = try await openVault(on: server)
        let stranger = try VaultKey.generate()
        await #expect(throws: VaultEncryptionError.keyDoesNotMatch) {
            try await VaultEncryption.setRecoveryKey(on: adapter, key: stranger, configuration: fastEncryption)
        }
    }

    @Test func recoveryKeyCanBeRemovedWithoutAReplacement() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let recovery = try #require(created.recoveryKey)
        try await putFile(created, "a.md", "alpha")
        let filesBefore = await storedFiles(server)
        let adapter = InMemorySyncAdapter(server: server)
        try await VaultEncryption.removeRecoveryKey(on: adapter, key: created.key)
        // The old words open nothing, there is no recovery key at all, the password and the data are untouched.
        await #expect(throws: VaultEncryptionError.noRecoveryKey) {
            try await VaultEncryption.unlock(adapter, recoveryKey: recovery, configuration: fastEncryption)
        }
        let opened = try await openVault(on: server)
        #expect(opened.key.exportedBytes() == created.key.exportedBytes())
        #expect(try await opened.adapter.read("a.md").data == Data("alpha".utf8))
        #expect(await storedFiles(server) == filesBefore)
        guard case .encrypted(let header, _) = try await VaultEncryption.inspect(adapter) else {
            Issue.record("the vault is gone")
            return
        }
        #expect(header.recoveryWrap == nil)
    }

    @Test func removingTheRecoveryKeyAgainChangesNothing() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let adapter = InMemorySyncAdapter(server: server)
        try await VaultEncryption.removeRecoveryKey(on: adapter, key: created.key)
        let before = await server.snapshot
        let version = await server.version(VaultHeader.fileName)
        try await VaultEncryption.removeRecoveryKey(on: adapter, key: created.key)
        #expect(await server.snapshot == before)
        #expect(await server.version(VaultHeader.fileName) == version)
    }

    @Test func recoveryKeyIsNotRemovedWithAKeyOfAnotherVault() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let recovery = try #require(created.recoveryKey)
        let adapter = InMemorySyncAdapter(server: server)
        await #expect(throws: VaultEncryptionError.keyDoesNotMatch) {
            try await VaultEncryption.removeRecoveryKey(on: adapter, key: try VaultKey.generate())
        }
        _ = try await VaultEncryption.unlock(adapter, recoveryKey: recovery, configuration: fastEncryption)
    }

    @Test func secondSetupOnTheSameStoreIsRefused() async throws {
        let server = InMemoryRemoteServer()
        _ = try await createVault(on: server)
        let before = await server.snapshot
        await #expect(throws: VaultEncryptionError.alreadyEncrypted) { try await createVault(on: server) }
        let after = await server.snapshot
        #expect(after == before)
    }

    @Test func keyStoreRoundTripsAndChecksTheHeader() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        try await putFile(created, "a.md", "alpha")
        let store = InMemoryVaultKeyStore()
        let missing = try await store.loadKey(account: "vault-1")
        #expect(missing == nil)
        await store.saveKey(created.key, account: "vault-1")
        let loaded = try #require(await store.loadKey(account: "vault-1"))
        let adapter = InMemorySyncAdapter(server: server)
        let opened = try await VaultEncryption.unlock(adapter, key: loaded, configuration: fastEncryption)
        let file = try await opened.read("a.md")
        #expect(file.data == Data("alpha".utf8))

        // A key of another vault (the store was set up again) is refused with a clear error.
        let foreign = try await createVault(on: InMemoryRemoteServer())
        await #expect(throws: VaultEncryptionError.keyDoesNotMatch) {
            try await VaultEncryption.unlock(adapter, key: foreign.key, configuration: fastEncryption)
        }
        await store.removeKey(account: "vault-1")
        let removed = try await store.loadKey(account: "vault-1")
        #expect(removed == nil)
    }

    // MARK: What a hostile server can do with the header

    @Test func hostileKDFParametersAreRefusedByThePolicy() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        var header = try VaultHeader.parse(try #require(await server.data(VaultHeader.fileName)))
        let adapter = InMemorySyncAdapter(server: server)
        let strict = VaultEncryptionConfiguration()  // the standard policy: at least 19 MiB
        // The vault was created with 64 KiB under the test policy: the standard policy refuses to even try.
        await #expect(throws: VaultEncryptionError.kdfParametersOutOfRange) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: strict)
        }
        // Parameters edited on the server break the wrap instead of weakening it.
        header.kdf.iterations = 1
        await server.put(VaultHeader.fileName, try header.encoded())
        await #expect(throws: VaultEncryptionError.wrongPassword) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }
        header.kdf.iterations = 20_000_000
        await server.put(VaultHeader.fileName, try header.encoded())
        await #expect(throws: VaultEncryptionError.kdfParametersOutOfRange) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }
        _ = created
    }

    @Test func hostileArgon2idCostsAreRefusedOrBreakTheWrap() async throws {
        let server = InMemoryRemoteServer()
        _ = try await createVault(on: server)
        var header = try VaultHeader.parse(try #require(await server.data(VaultHeader.fileName)))
        let adapter = InMemorySyncAdapter(server: server)
        header.kdf.memoryKiB = 1 << 30  // a request for 1 TiB
        await server.put(VaultHeader.fileName, try header.encoded())
        await #expect(throws: VaultEncryptionError.kdfParametersOutOfRange) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }
        header.kdf.memoryKiB = 8  // inside the test policy, but the wrap is bound to 64
        await server.put(VaultHeader.fileName, try header.encoded())
        await #expect(throws: VaultEncryptionError.wrongPassword) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }
        header.kdf.memoryKiB = nil
        await server.put(VaultHeader.fileName, try header.encoded())
        await #expect(throws: VaultEncryptionError.kdfParametersOutOfRange) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }
    }

    @Test func aVaultMadeWithPBKDF2IsRefusedWithATypedError() async throws {
        let server = InMemoryRemoteServer()
        _ = try await createVault(on: server)
        let adapter = InMemorySyncAdapter(server: server)
        var header = try VaultHeader.parse(try #require(await server.data(VaultHeader.fileName)))
        header.kdf = .init(alg: "PBKDF2-HMAC-SHA256", iterations: 600_000, salt: header.kdf.salt)
        await server.put(VaultHeader.fileName, try header.encoded())
        await #expect(throws: VaultEncryptionError.unsupportedKDF("PBKDF2-HMAC-SHA256")) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }
        await #expect(throws: VaultEncryptionError.unsupportedKDF("PBKDF2-HMAC-SHA256")) {
            try await VaultEncryption.changePassword(
                on: adapter, from: testPassword, to: "new password", configuration: fastEncryption)
        }
    }

    @Test func newHeadersAndPasswordChangesWriteArgon2idWithTheConfiguredCosts() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let adapter = InMemorySyncAdapter(server: server)
        let first = try VaultHeader.parse(try #require(await server.data(VaultHeader.fileName)))
        #expect(first.kdf.alg == "Argon2id" && first.kdf.iterations == 2)
        #expect(first.kdf.memoryKiB == 64 && first.kdf.parallelism == 1 && first.kdf.salt.count == 16)

        var costlier = fastEncryption
        costlier.timeCost = 3
        costlier.memoryKiB = 128
        try await VaultEncryption.changePassword(
            on: adapter, from: testPassword, to: "new password", configuration: costlier)
        let changed = try VaultHeader.parse(try #require(await server.data(VaultHeader.fileName)))
        #expect(changed.kdf.alg == "Argon2id" && changed.kdf.iterations == 3 && changed.kdf.memoryKiB == 128)
        #expect(changed.kdf.salt != first.kdf.salt)
        _ = try changed.unlock(password: "new password", policy: fastEncryption.policy)

        let recovery = try #require(created.recoveryKey)
        try await VaultEncryption.resetPassword(
            on: adapter, recoveryKey: recovery, to: "after the loss", configuration: fastEncryption)
        let reset = try VaultHeader.parse(try #require(await server.data(VaultHeader.fileName)))
        #expect(reset.kdf.alg == "Argon2id" && reset.kdf.iterations == 2 && reset.kdf.memoryKiB == 64)
        _ = try reset.unlock(password: "after the loss", policy: fastEncryption.policy)
    }

    @Test func damagedOrUnknownHeaderIsRefused() async throws {
        let server = InMemoryRemoteServer()
        _ = try await createVault(on: server)
        let adapter = InMemorySyncAdapter(server: server)
        let good = try #require(await server.data(VaultHeader.fileName))

        await server.put(VaultHeader.fileName, Data("not json".utf8))
        await #expect(throws: VaultEncryptionError.self) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }
        var newer = try VaultHeader.parse(good)
        newer.version = 2
        await server.put(VaultHeader.fileName, try newer.encoded())
        await #expect(throws: VaultEncryptionError.unsupportedVersion(2)) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }
        var swapped = try VaultHeader.parse(good)
        swapped.vaultID = Base64URL.encode(Data(repeating: 5, count: 16))  // a wrap moved to another vault ID
        await server.put(VaultHeader.fileName, try swapped.encoded())
        await #expect(throws: VaultEncryptionError.wrongPassword) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }
    }

    @Test func headerHoldsNoSecret() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let recovery = try #require(created.recoveryKey)
        let text = try #require(await server.text(VaultHeader.fileName))
        #expect(!text.contains(testPassword))
        #expect(!text.contains(created.key.exportedBytes().base64EncodedString()))
        #expect(!text.contains(Base64URL.encode(created.key.exportedBytes())))
        #expect(!text.contains(recovery.entropy.base64EncodedString()))
        for word in recovery.words { #expect(!text.contains(word + " ")) }
        #expect(text.contains("\"format\" : \"note62-vault\""))
    }

    @Test func headerEditedOnTheServerNeverOpensWithAWrongResult() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let adapter = InMemorySyncAdapter(server: server)
        let good = try VaultHeader.parse(try #require(await server.data(VaultHeader.fileName)))
        let recovery = try #require(created.recoveryKey)

        var unknownAlgorithm = good
        unknownAlgorithm.kdf.alg = "scrypt"
        await server.put(VaultHeader.fileName, try unknownAlgorithm.encoded())
        await #expect(throws: VaultEncryptionError.unsupportedKDF("scrypt")) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }

        var otherSalt = good
        otherSalt.kdf.salt[0] ^= 1
        await server.put(VaultHeader.fileName, try otherSalt.encoded())
        await #expect(throws: VaultEncryptionError.wrongPassword) {
            try await VaultEncryption.unlock(adapter, password: testPassword, configuration: fastEncryption)
        }

        var damagedRecovery = good
        damagedRecovery.recoveryWrap?.sealed[0] ^= 1
        await server.put(VaultHeader.fileName, try damagedRecovery.encoded())
        await #expect(throws: VaultEncryptionError.wrongRecoveryKey) {
            try await VaultEncryption.unlock(adapter, recoveryKey: recovery, configuration: fastEncryption)
        }
        // The password wrap is independent of the recovery wrap.
        _ = try await openVault(on: server)
    }
}

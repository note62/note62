import Foundation
import Testing

@testable import SyncKit

/// Findings of the code review of the encryption layer.
@Suite struct EncryptedReviewTests {
    @Test func moveWithoutConditionalWritesKeepsBothPathsWhenTheSourceChangedMeanwhile() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let hooks = AdapterHooks()
        let raw = InMemorySyncAdapter(server: server, capabilities: [], hooks: hooks)
        let adapter = try await VaultEncryption.unlock(raw, key: created.key, configuration: fastEncryption)
        _ = try await adapter.write("a.md", data: Data("old".utf8), condition: .createOnly)
        let sourcePath = try VaultCrypto.encryptPath("a.md", key: created.key)
        let newer = try VaultCrypto.encryptFile(
            Data("newer from another device".utf8), path: "a.md", key: created.key, salt: Data(repeating: 4, count: 32))
        let flag = OnceFlag()
        hooks.setInterleave { operation, _ in
            guard operation == "write", flag.take() else { return }
            await server.put(sourcePath, newer)  // another device writes the source while the target is written
        }
        await #expect(throws: SyncAdapterError.preconditionFailed("a.md")) {
            try await adapter.move(from: "a.md", to: "b.md")
        }
        let source = try await adapter.read("a.md")
        #expect(source.data == Data("newer from another device".utf8))
        let target = try await adapter.read("b.md")
        #expect(target.data == Data("old".utf8))
    }

    @Test func incrementalListingThatDeletesTheHeaderIsRefusedAndTheCursorStays() async throws {
        let server = InMemoryRemoteServer()
        let clock = TestClock()
        let created = try await createVault(on: server)
        let raw = InMemorySyncAdapter(server: server, capabilities: [.conditionalWrite, .changeToken])
        let adapter = try await VaultEncryption.unlock(raw, key: created.key, configuration: fastEncryption)
        let device = TestDevice("Mac", clock: clock, encrypted: adapter)
        await device.edit("a.md", "alpha")
        try await device.sync()
        try await device.sync()  // an incremental run
        let before = await device.engine.remoteToken
        #expect(before != nil)

        await server.remove(VaultHeader.fileName)
        await #expect(throws: VaultEncryptionError.headerMissing) { try await device.sync() }
        let after = await device.engine.remoteToken
        #expect(after == before)
    }

    @Test func headerUpdateWithoutConditionalWritesDoesNotOverwriteANewerHeader() async throws {
        let server = InMemoryRemoteServer()
        _ = try await createVault(on: server)
        let hooks = AdapterHooks()
        let adapter = InMemorySyncAdapter(server: server, capabilities: [], hooks: hooks)
        let other = InMemorySyncAdapter(server: server)
        // Another device changes the password after this one read the header and before it writes.
        let flag = OnceFlag()
        hooks.setInterleave { operation, _ in
            guard operation == "stat", flag.take() else { return }
            try? await VaultEncryption.changePassword(
                on: other, from: testPassword, to: "second", configuration: fastEncryption)
        }
        await #expect(throws: VaultEncryptionError.headerChanged) {
            try await VaultEncryption.changePassword(
                on: adapter, from: testPassword, to: "first", configuration: fastEncryption)
        }
        // The newer header stayed.
        _ = try await openVault(on: server, password: "second")
        await #expect(throws: VaultEncryptionError.wrongPassword) { try await openVault(on: server, password: "first") }
    }
}

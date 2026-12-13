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

    /// Reports the header with a constant version and the racy flag, as a store with unreliable ETags does.
    private struct RacyHeaderAdapter: SyncAdapter {
        let base: InMemorySyncAdapter
        var identifier: String { base.identifier }
        var capabilities: SyncCapabilities { base.capabilities }

        private func marked(_ info: RemoteFileInfo) -> RemoteFileInfo {
            guard info.path == VaultHeader.fileName else { return info }
            return RemoteFileInfo(path: info.path, version: "same", size: info.size, isRacy: true)
        }

        func list(since token: String?) async throws -> RemoteListing {
            var listing = try await base.list(since: token)
            listing.entries = listing.entries.map(marked)
            return listing
        }

        func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path).map(marked) }

        func read(_ path: String) async throws -> RemoteFile {
            var file = try await base.read(path)
            file.info = marked(file.info)
            return file
        }

        func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
            try await base.write(path, data: data, condition: condition)
        }

        func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
            try await base.move(from: source, to: destination)
        }

        func delete(_ path: String, ifVersion version: String?) async throws {
            try await base.delete(path, ifVersion: version)
        }
    }

    @Test func headerReplacedWithTheSameRacyVersionIsStillNoticed() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        let adapter = try await VaultEncryption.unlock(
            RacyHeaderAdapter(base: InMemorySyncAdapter(server: server)), key: created.key,
            configuration: fastEncryption)
        _ = try await adapter.list(since: nil)
        _ = try await adapter.list(since: nil)  // the same version again: still fine
        let stranger = InMemoryRemoteServer()
        _ = try await createVault(on: stranger)
        let foreign = try #require(await stranger.data(VaultHeader.fileName))
        await server.put(VaultHeader.fileName, foreign)  // another vault, reported with the same version
        await #expect(throws: VaultEncryptionError.vaultChanged) { try await adapter.list(since: nil) }
    }
}

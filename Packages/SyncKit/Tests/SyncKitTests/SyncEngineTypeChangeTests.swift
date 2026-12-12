import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// The adapter of a test: lists like the in-memory one, except that an incremental listing is what the test says
/// (as an adapter of a server that reports the changed paths would give it).
private struct ScriptedAdapter: SyncAdapter {
    let inner: InMemorySyncAdapter
    let incremental: @Sendable (InMemorySyncAdapter) async throws -> RemoteListing

    var identifier: String { inner.identifier }
    var capabilities: SyncCapabilities { inner.capabilities }

    func list(since token: String?) async throws -> RemoteListing {
        token == nil ? try await inner.list(since: nil) : try await incremental(inner)
    }
    func stat(_ path: String) async throws -> RemoteFileInfo? { try await inner.stat(path) }
    func read(_ path: String) async throws -> RemoteFile { try await inner.read(path) }
    func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        try await inner.write(path, data: data, condition: condition)
    }
    func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        try await inner.move(from: source, to: destination)
    }
    func delete(_ path: String, ifVersion version: String?) async throws {
        try await inner.delete(path, ifVersion: version)
    }
}

@Suite struct SyncEngineTypeChangeTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    private func engine(
        _ local: InMemoryLocalStore, _ storage: InMemoryStateStorage,
        incremental: @escaping @Sendable (InMemorySyncAdapter) async throws -> RemoteListing
    ) -> SyncEngine {
        let inner = InMemorySyncAdapter(server: server, capabilities: [.conditionalWrite, .changeToken])
        return SyncEngine(
            local: local, adapter: ScriptedAdapter(inner: inner, incremental: incremental), storage: storage,
            options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
    }

    @Test func aFileThatBecameAFolderIsRemovedLocallyAndItsFilesArrive() async throws {
        let local = InMemoryLocalStore(clock: clock)
        let storage = InMemoryStateStorage()
        _ = await server.put("x", "a file\n")
        try await engine(local, storage) { _ in RemoteListing(entries: [], token: "t") }.sync()
        #expect(await local.text("x") == "a file\n")

        await server.remove("x")
        _ = await server.put("x/a.md", "inside\n")
        clock.advance(by: 10)
        try await engine(local, storage) { inner in
            let file = try #require(await inner.stat("x/a.md"))
            return RemoteListing(entries: [file], token: "t2", isComplete: false, completeFolders: ["x"])
        }.sync()
        #expect(await local.text("x") == nil)
        #expect(await local.text("x/a.md") == "inside\n")
    }

    @Test func aFolderThatBecameAFileTakesItsOldFilesWithIt() async throws {
        let local = InMemoryLocalStore(clock: clock)
        let storage = InMemoryStateStorage()
        _ = await server.put("x/a.md", "one\n")
        _ = await server.put("x/deep/b.md", "two\n")
        try await engine(local, storage) { _ in RemoteListing(entries: [], token: "t") }.sync()
        #expect(await local.text("x/deep/b.md") == "two\n")

        await server.remove("x/a.md")
        await server.remove("x/deep/b.md")
        _ = await server.put("x", "now a file\n")
        clock.advance(by: 10)
        try await engine(local, storage) { inner in
            let file = try #require(await inner.stat("x"))
            return RemoteListing(entries: [file], token: "t2", isComplete: false)
        }.sync()
        #expect(await local.text("x") == "now a file\n")
        #expect(await local.text("x/a.md") == nil)
        #expect(await local.text("x/deep/b.md") == nil)
    }
}

/// The same changes of kind on a real folder (`VaultLocalStore`), which cannot hold a file and a folder of one name.
@Suite struct SyncEngineTypeChangeOnDiskTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    /// A folder of its own, the store over it and an empty state.
    private struct Setup {
        let store: VaultLocalStore
        let directory: URL
        let storage = InMemoryStateStorage()
    }

    private func setUp() throws -> Setup {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dir-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return Setup(store: VaultLocalStore(vault: try Vault.open(at: directory)), directory: directory)
    }

    private func engine(
        _ store: VaultLocalStore, _ storage: InMemoryStateStorage,
        incremental: @escaping @Sendable (InMemorySyncAdapter) async throws -> RemoteListing
    ) -> SyncEngine {
        let inner = InMemorySyncAdapter(server: server, capabilities: [.conditionalWrite, .changeToken])
        return SyncEngine(
            local: store, adapter: ScriptedAdapter(inner: inner, incremental: incremental), storage: storage,
            options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
    }

    @Test func aFolderThatBecameAFileLeavesNoFolderBehind() async throws {
        let setup = try setUp()
        let (store, directory, storage) = (setup.store, setup.directory, setup.storage)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.put("x/a.md", "one\n")
        _ = await server.put("x/deep/b.md", "two\n")
        try await engine(store, storage) { _ in RemoteListing(entries: [], token: "t") }.sync()
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("x/deep/b.md").path))

        await server.remove("x/a.md")
        await server.remove("x/deep/b.md")
        _ = await server.put("x", "now a file\n")
        clock.advance(by: 10)
        let report = try await engine(store, storage) { inner in
            let file = try #require(await inner.stat("x"))
            return RemoteListing(entries: [file], token: "t2", isComplete: false)
        }.sync()
        #expect(report.failed.isEmpty && report.deferred.isEmpty)
        #expect(try String(contentsOf: directory.appendingPathComponent("x"), encoding: .utf8) == "now a file\n")
        #expect(try await storage.state?.remoteToken == "t2")
    }

    @Test func aFileThatBecameAFolderWithALocalEditIsNotLostAndTheTokenStays() async throws {
        let setup = try setUp()
        let (store, directory, storage) = (setup.store, setup.directory, setup.storage)
        defer { try? FileManager.default.removeItem(at: directory) }
        _ = await server.put("x", "a file\n")
        try await engine(store, storage) { _ in RemoteListing(entries: [], token: "t") }.sync()
        // Edited here, replaced by a folder there.
        try Data("edited here\n".utf8).write(to: directory.appendingPathComponent("x"))
        await server.remove("x")
        _ = await server.put("x/a.md", "inside\n")
        clock.advance(by: 10)
        let report = try await engine(store, storage) { inner in
            let file = try #require(await inner.stat("x/a.md"))
            return RemoteListing(entries: [file], token: "t2", isComplete: false, completeFolders: ["x"])
        }.sync()
        // The edit is never deleted: it stays where it is and is sent again. What cannot be placed below it is
        // reported as failed, so the token does not move and the next run tries again.
        #expect(try String(contentsOf: directory.appendingPathComponent("x"), encoding: .utf8) == "edited here\n")
        #expect(report.failed.map(\.path) == ["x/a.md"])
        #expect(try await storage.state?.remoteToken != "t2")
    }
}

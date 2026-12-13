import Foundation
import Testing
import VaultKit

@testable import SyncKit

@Suite struct StorageTests {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("synckit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func stateAndBaseContentRoundTrip() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = FileSyncStateStorage(directory: directory.appendingPathComponent("sync"))
        #expect(try await storage.loadState() == nil)

        let state = SyncState(
            remoteIdentifier: "https://example.org/dav/", remoteToken: "42",
            entries: [
                "Notes/a.md": SyncBaseEntry(
                    hash: ContentHash.sha256Hex(Data("x".utf8)), size: 1, modified: 1_800_000_000.25,
                    remoteVersion: "\"abc\"",
                    recordedAt: 1_800_000_010.5)
            ])
        try await storage.saveState(state)
        #expect(try await storage.loadState() == state)

        let hash = ContentHash.sha256Hex(Data("body".utf8))
        try await storage.saveBaseContent(Data("body".utf8), hash: hash)
        #expect(try await storage.baseContent(hash: hash) == Data("body".utf8))
        #expect(try await storage.baseContent(hash: String(repeating: "0", count: 64)) == nil)
        #expect(try await storage.baseContent(hash: "../state.json") == nil)  // never a path
        try await storage.pruneBaseContent(keeping: [])
        #expect(try await storage.baseContent(hash: hash) == nil)
    }

    @Test func stateFormatIsStableJSON() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = FileSyncStateStorage(directory: directory)
        try await storage.saveState(SyncState(remoteToken: "7"))
        let json = try String(contentsOf: directory.appendingPathComponent("state.json"), encoding: .utf8)
        #expect(json == #"{"conflicts":[],"entries":{},"formatVersion":1,"remoteToken":"7"}"#)
    }

    @Test func corruptStateFileStartsOverInsteadOfFailing() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not json".utf8).write(to: directory.appendingPathComponent("state.json"))
        let server = InMemoryRemoteServer()
        await server.put("a.md", "remote\n")
        let clock = TestClock()
        let local = InMemoryLocalStore(clock: clock)
        await local.put("a.md", "remote\n")
        let engine = SyncEngine(
            local: local, adapter: InMemorySyncAdapter(server: server),
            storage: FileSyncStateStorage(directory: directory), options: SyncOptions(deviceName: "Mac"),
            clock: { clock.now })
        let report = try await engine.sync()
        #expect(report.stateWasReset)
        #expect(report.conflicts.isEmpty)
        #expect(try await FileSyncStateStorage(directory: directory).loadState()?.entries.keys.sorted() == ["a.md"])
    }

    @Test func vaultStoreScansWritesMovesAndTrashes() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = try Vault.open(at: directory)
        let store = VaultLocalStore(vault: vault)
        let data = Data("hello\r\nbinary-ish \u{0}".utf8)  // written byte for byte, no normalization

        #expect(try await store.write(data, to: "Notes/Deep/a.md", expectedHash: nil))
        #expect(try await store.write(data, to: "Notes/Deep/a.md", expectedHash: nil) == false)  // exists
        #expect(try await store.read("Notes/Deep/a.md") == data)
        let wrongHash = String(repeating: "0", count: 64)
        #expect(try await store.write(Data("x".utf8), to: "Notes/Deep/a.md", expectedHash: wrongHash) == false)
        #expect(
            try await store.write(Data("new".utf8), to: "Notes/Deep/a.md", expectedHash: ContentHash.sha256Hex(data)))
        #expect(try await store.write(Data("x".utf8), to: "missing.md", expectedHash: wrongHash) == false)

        let scanned = try await store.scan()
        #expect(scanned.map(\.path) == ["Notes/Deep/a.md"])
        #expect(scanned.first?.size == 3)
        #expect(try await store.stat("Notes/Deep/a.md")?.size == 3)
        #expect(try await store.stat("nope.md") == nil)

        try await store.move(from: "Notes/Deep/a.md", to: "b.md")
        #expect(try await store.read("b.md") == Data("new".utf8))
        await #expect(throws: (any Error).self) { try await store.move(from: "b.md", to: "b.md") }

        try await store.trash("b.md")
        #expect(try await store.scan().isEmpty)
        // `.trash-times.*` is the ledger of the moments, not a trashed file.
        let trashed = try FileManager.default.contentsOfDirectory(
            atPath: directory.appendingPathComponent(".trash").path
        ).filter { !$0.hasPrefix(".trash-times.") }
        #expect(trashed == ["b.md"])
    }

    @Test func engineSynchronizesARealVaultThroughTheStore() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let vault = try Vault.open(at: directory)
        try vault.writeNote("# Hello\n", to: "Notes/hello.md")
        let server = InMemoryRemoteServer()
        let engine = SyncEngine(
            local: VaultLocalStore(vault: vault), adapter: InMemorySyncAdapter(server: server),
            storage: InMemoryStateStorage(), options: SyncOptions(deviceName: "Mac"))
        let report = try await engine.sync()
        #expect(report.uploaded == ["Notes/hello.md"])
        #expect(await server.text("Notes/hello.md") == "# Hello\n")

        await server.put("Notes/new.md", "from server\n")
        await server.remove("Notes/hello.md")
        let second = try await engine.sync()
        #expect(second.downloaded == ["Notes/new.md"])
        #expect(second.deletedLocal == ["Notes/hello.md"])
        #expect(try vault.readNote(at: "Notes/new.md") == "from server\n")
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent(".trash/Notes/hello.md").path))
    }
}

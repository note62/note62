import Foundation
import Testing
import VaultKit

@testable import SyncKit

@Suite struct SyncEngineIgnoreTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    @Test func fileEditedWhileACaseOnlyRenameIsAppliedLocallyIsUploadedLater() async throws {
        let mac = TestDevice("Mac", server: server, clock: clock)
        await mac.edit("old.md", "content that is renamed\n")
        try await mac.sync()
        _ = try await InMemorySyncAdapter(server: server).move(from: "old.md", to: "OLD.md")
        let clock = self.clock
        await mac.local.setBeforeOperation { store, operation in
            guard operation == "move" else { return }
            await store.put("old.md", "edited by the user meanwhile\n")
            clock.advance(by: 100)  // old enough for a wrongly recorded size and time to be trusted
        }
        try await mac.sync()
        await mac.local.setBeforeOperation(nil)
        try await mac.sync(advance: 100)
        #expect(await server.text("OLD.md") == "edited by the user meanwhile\n")
    }

    @Test func fileThatBecameIgnoredIsNeitherDeletedNorTouchedOnTheServer() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ign-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let storage = InMemoryStateStorage()
        func makeEngine(ignoring patterns: [String]) throws -> (SyncEngine, VaultLocalStore) {
            let vault = try Vault.open(at: directory, ignore: IgnoreRules(patterns: patterns))
            let store = VaultLocalStore(vault: vault)
            let engine = SyncEngine(
                local: store, adapter: InMemorySyncAdapter(server: server), storage: storage,
                options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
            return (engine, store)
        }
        let (first, store) = try makeEngine(ignoring: [])
        #expect(try await store.write(Data("a\n".utf8), to: "a.md", expectedHash: nil))
        #expect(try await store.write(Data("b\n".utf8), to: "b.md", expectedHash: nil))
        clock.advance(by: 10)
        try await first.sync()
        #expect(await server.paths() == ["a.md", "b.md"])

        let (second, _) = try makeEngine(ignoring: ["a.md"])
        await server.put("a.md", "changed remotely\n")
        clock.advance(by: 10)
        let report = try await second.sync()
        #expect(report.deletedRemote.isEmpty && report.downloaded.isEmpty && report.deletedLocal.isEmpty)
        #expect(await server.text("a.md") == "changed remotely\n")
        #expect(try Data(contentsOf: directory.appendingPathComponent("a.md")) == Data("a\n".utf8))
    }
}

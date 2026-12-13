import Foundation
import Testing

@testable import SyncKit

/// Which recorded states survive the wrapping of a store in the encryption layer (ADR 0008, point 7).
struct CarriedStateTests {
    @Test func theStateOfAStoreCarriesOverToTheSameStoreBehindTheEncryptionLayer() {
        let store = "https://example.test/dav/"
        #expect(SyncEngine.carriesOver(from: store, to: store + "#n62enc:vault1"))
    }

    @Test func nothingElseCarriesOver() {
        let store = "https://example.test/dav/"
        // Another vault in the same place, the other direction, another store, the same store.
        #expect(!SyncEngine.carriesOver(from: store + "#n62enc:vault1", to: store + "#n62enc:vault2"))
        #expect(!SyncEngine.carriesOver(from: store + "#n62enc:vault1", to: store))
        #expect(!SyncEngine.carriesOver(from: store, to: "https://other.test/dav/#n62enc:vault1"))
        #expect(!SyncEngine.carriesOver(from: store, to: store))
        #expect(!SyncEngine.carriesOver(from: store, to: store + "x#n62enc:vault1"))
    }
}

/// The carried-over state is checked against the listing even when the first run after the conversion fails.
struct CarriedStateInterruptedTests {
    private let plain = "memory://store"
    private let wrapped = "memory://store#n62enc:vault1"

    private func engine(
        _ identifier: String, server: InMemoryRemoteServer, local: InMemoryLocalStore, storage: InMemoryStateStorage,
        hooks: AdapterHooks = AdapterHooks()
    ) -> SyncEngine {
        SyncEngine(
            local: local, adapter: InMemorySyncAdapter(server: server, identifier: identifier, hooks: hooks),
            storage: storage, options: SyncOptions(deviceName: "Test"))
    }

    @Test func aFailedFirstRunKeepsTheStateOpenToTheCheck() async throws {
        let server = InMemoryRemoteServer()
        let local = InMemoryLocalStore(clock: TestClock())
        let storage = InMemoryStateStorage()
        for name in ["a.md", "b.md", "c.md"] { await local.put(name, "# \(name)\n") }
        try await engine(plain, server: server, local: local, storage: storage).sync()

        // The first run after the conversion fails in the listing, in the scan of the files, or is cancelled.
        let failing = AdapterHooks()
        failing.setFault { operation, _ in operation == "list" ? .networkBefore : nil }
        await #expect(throws: (any Error).self) {
            _ = try await engine(wrapped, server: server, local: local, storage: storage, hooks: failing).sync()
        }
        #expect(await storage.state?.remoteIdentifier == plain)

        // Another start of the app: the server lost a file the state knows. The state is discarded, not trusted,
        // so nothing is deleted here and the file goes back up.
        await server.remove("b.md")
        let report = try await engine(wrapped, server: server, local: local, storage: storage).sync()
        #expect(report.stateWasReset)
        #expect(report.deletedLocal.isEmpty)
        #expect(await local.text("b.md") == "# b.md\n")
        #expect(await server.text("b.md") == "# b.md\n")
        #expect(await storage.state?.remoteIdentifier == wrapped)
    }

    @Test func aConfirmedStateIsSavedUnderTheNewIdentifier() async throws {
        let server = InMemoryRemoteServer()
        let local = InMemoryLocalStore(clock: TestClock())
        let storage = InMemoryStateStorage()
        await local.put("a.md", "# a\n")
        try await engine(plain, server: server, local: local, storage: storage).sync()
        let report = try await engine(wrapped, server: server, local: local, storage: storage).sync()
        #expect(!report.stateWasReset)
        #expect(await storage.state?.remoteIdentifier == wrapped)
    }
}

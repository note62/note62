import Foundation
import Testing
import VaultKit

@testable import SyncKit

@Suite struct SyncEngineScopeTests {
    let server = InMemoryRemoteServer()
    let clock = TestClock()

    // MARK: The change token does not move past changes that were left out

    @Test func remoteChangeLeftOutByTheScopeIsDownloadedWhenTheScopeGrowsAgain() async throws {
        let narrowings: [@Sendable (inout SyncOptions) -> Void] = [
            { $0.filter = SyncFilter(extraPatterns: ["a.md"]) },
            { $0.maximumFileSize = 3 },
        ]
        for narrow in narrowings {
            let server = InMemoryRemoteServer()
            let capabilities: SyncCapabilities = [.conditionalWrite, .changeToken]
            let local = InMemoryLocalStore(clock: clock)
            let storage = InMemoryStateStorage()
            func engine(narrowed: Bool) -> SyncEngine {
                var options = SyncOptions(deviceName: "Mac")
                if narrowed { narrow(&options) }
                return SyncEngine(
                    local: local, adapter: InMemorySyncAdapter(server: server, capabilities: capabilities),
                    storage: storage, options: options, clock: { [clock] in clock.now })
            }
            await local.put("a.md", "one\n")
            clock.advance(by: 10)
            try await engine(narrowed: false).sync()

            let phone = TestDevice("Phone", server: server, clock: clock, capabilities: capabilities)
            try await phone.sync()
            await phone.edit("a.md", "two\n")
            try await phone.sync()

            clock.advance(by: 10)
            try await engine(narrowed: true).sync()  // the remote change is outside the scope
            #expect(await local.text("a.md") == "one\n")

            clock.advance(by: 10)
            try await engine(narrowed: false).sync()  // the scope is as before: the change must arrive
            #expect(await local.text("a.md") == "two\n")
        }
    }

    @Test func aFileOverTheLimitDoesNotKeepTheTokenFromBeingStored() async throws {
        let capabilities: SyncCapabilities = [.conditionalWrite, .changeToken]
        let local = InMemoryLocalStore(clock: clock)
        let storage = InMemoryStateStorage()
        func engine(limit: Int64) -> SyncEngine {
            var options = SyncOptions(deviceName: "Mac")
            options.maximumFileSize = limit
            return SyncEngine(
                local: local, adapter: InMemorySyncAdapter(server: server, capabilities: capabilities),
                storage: storage, options: options, clock: { [clock] in clock.now })
        }
        _ = await server.put("big.md", "much too long for the limit\n")
        _ = await server.put("small.md", "a\n")
        try await engine(limit: 10).sync()
        // The oversized file is left out for good, and that no longer makes every run a full listing.
        let state = try #require(await storage.state)
        #expect(state.remoteToken != nil)
        #expect(state.remoteTokenScope != nil)
        // A larger limit changes the scope: the token is not used and the file is found by the full listing.
        clock.advance(by: 10)
        try await engine(limit: 1000).sync()
        #expect(await local.text("big.md") == "much too long for the limit\n")
    }

    // MARK: A case-only rename of a folder

    @Test func caseOnlyRenameOfAFolderRenamesTheFolderOnDiskToo() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dir-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = VaultLocalStore(vault: try Vault.open(at: directory))
        let engine = SyncEngine(
            local: store, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        #expect(try await store.write(Data("one\n".utf8), to: "Notes/a.md", expectedHash: nil))
        clock.advance(by: 10)
        try await engine.sync()
        _ = try await InMemorySyncAdapter(server: server).move(from: "Notes/a.md", to: "notes/a.md")

        clock.advance(by: 10)
        let report = try await engine.sync()
        #expect(report.moved == [.init(from: "Notes/a.md", to: "notes/a.md")])
        // What the next scan sees must be the spelling that is recorded, or the file never matches its entry again.
        #expect(try await store.scan().map(\.path) == ["notes/a.md"])
        for _ in 0..<2 {
            clock.advance(by: 10)
            let next = try await engine.sync()
            #expect(next.collisions.isEmpty && next.madeNoChanges)
            #expect(await server.paths() == ["notes/a.md"])
        }
    }
}

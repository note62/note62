import Foundation
import Testing

@testable import SyncKit

/// "Replace the remote version with the local one" for a name the server stores in another Unicode form.
@Suite struct RemoteNameReplacementTests {
    private static let issue = ListingIssue(kind: .nameNotNFC, name: "Cafe\u{301}.md")

    private struct Setup {
        let clock = TestClock()
        let local: InMemoryLocalStore
        let server = InMemoryRemoteServer()
        let storage = InMemoryStateStorage()

        init() { local = InMemoryLocalStore(clock: clock) }

        func engine(
            issues: [ListingIssue] = [RemoteNameReplacementTests.issue], maximumFileSize: Int64? = nil
        ) -> SyncEngine {
            clock.advance(by: 10)
            var options = SyncOptions(deviceName: "Mac")
            if let maximumFileSize { options.maximumFileSize = maximumFileSize }
            let adapter = InMemorySyncAdapter(
                server: server, capabilities: [.conditionalWrite, .changeToken], issues: issues)
            return SyncEngine(
                local: local, adapter: adapter, storage: storage, options: options,
                clock: { [clock] in clock.now })
        }
    }

    @Test func removesTheRemoteNameForgetsTheIssueAndListsEverythingNext() async throws {
        let setup = Setup()
        await setup.local.put("Caf\u{E9}.md", "local\n")
        let first = setup.engine()
        let firstReport = try await first.sync()
        #expect(firstReport.listingIssues == [Self.issue])
        #expect(await first.remoteToken != nil)

        let engine = setup.engine()
        try await engine.replaceRemoteName(Self.issue)

        #expect(await setup.server.removedRawNames == [Self.issue.name])
        let state = try #require(await setup.storage.loadState())
        #expect(state.listingIssues == [])
        #expect(state.remoteToken == nil)
        // The adapter no longer reports the name, and the next run lists everything.
        let report = try await engine.sync()
        #expect(report.listingIssues.isEmpty)
        #expect(report.listingWasComplete)
    }

    @Test func refusesWithoutALocalFileBecauseTheRemoteOneMayBeTheOnlyCopy() async throws {
        let setup = Setup()
        await setup.local.put("other.md", "x\n")
        let engine = setup.engine()
        _ = try await engine.sync()
        await #expect(throws: SyncError.cannotReplaceRemoteName(Self.issue.name)) {
            try await engine.replaceRemoteName(Self.issue)
        }
        #expect(await setup.server.removedRawNames.isEmpty)
        let state = try #require(await setup.storage.loadState())
        #expect(state.listingIssues == [Self.issue])
    }

    @Test func refusesAFileThatTheNextRunWouldNotUpload() async throws {
        let setup = Setup()
        await setup.local.put("Caf\u{E9}.md", String(repeating: "x", count: 50))
        let engine = setup.engine(maximumFileSize: 10)
        await #expect(throws: SyncError.cannotReplaceRemoteName(Self.issue.name)) {
            try await engine.replaceRemoteName(Self.issue)
        }
        #expect(await setup.server.removedRawNames.isEmpty)
    }

    @Test func aBaseWithoutItsCounterpartOnTheServerDoesNotSendTheReplacementToTheTrash() async throws {
        let setup = Setup()
        await setup.local.put("Caf\u{E9}.md", "local\n")
        _ = try await setup.engine().sync()
        #expect(await setup.server.text("Caf\u{E9}.md") == "local\n")
        // The counterpart is gone from the server, the base of the file is still known.
        await setup.server.remove("Caf\u{E9}.md")

        let engine = setup.engine()
        try await engine.replaceRemoteName(Self.issue)
        _ = try await engine.sync()

        #expect(await setup.local.text("Caf\u{E9}.md") == "local\n")
        #expect(await setup.server.text("Caf\u{E9}.md") == "local\n")
    }

    @Test func aBaseWhoseCounterpartIsOnTheServerIsKept() async throws {
        let setup = Setup()
        await setup.local.put("Caf\u{E9}.md", "local\n")
        _ = try await setup.engine().sync()
        let engine = setup.engine()
        try await engine.replaceRemoteName(Self.issue)
        let state = try #require(await setup.storage.loadState())
        #expect(state.entries["Caf\u{E9}.md"] != nil)
    }

    @Test func refusesAnIssueThatIsNotANameInAnotherUnicodeForm() async throws {
        let setup = Setup()
        let foreign = ListingIssue(kind: .foreignName, name: "Caf\u{E9}.md")
        await setup.local.put("Caf\u{E9}.md", "local\n")
        await #expect(throws: SyncError.cannotReplaceRemoteName(foreign.name)) {
            try await setup.engine(issues: [foreign]).replaceRemoteName(foreign)
        }
        #expect(await setup.server.removedRawNames.isEmpty)
    }

    @Test func anAdapterThatCannotAddressTheNameLeavesTheIssueInPlace() async throws {
        struct Refusing: SyncAdapter {
            let base: InMemorySyncAdapter
            var identifier: String { base.identifier }
            var capabilities: SyncCapabilities { base.capabilities }
            func list(since token: String?) async throws -> RemoteListing { try await base.list(since: token) }
            func stat(_ path: String) async throws -> RemoteFileInfo? { try await base.stat(path) }
            func read(_ path: String) async throws -> RemoteFile { try await base.read(path) }
            func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
                try await base.write(path, data: data, condition: condition)
            }
            func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
                try await base.move(from: source, to: destination)
            }
            func delete(_ path: String, ifVersion version: String?) async throws {
                try await base.delete(path, ifVersion: version)
            }
            func listingProblems() async -> [ListingIssue] { [RemoteNameReplacementTests.issue] }
        }
        let setup = Setup()
        await setup.local.put("Caf\u{E9}.md", "local\n")
        let engine = SyncEngine(
            local: setup.local, adapter: Refusing(base: InMemorySyncAdapter(server: setup.server)),
            storage: setup.storage, options: SyncOptions(deviceName: "Mac"))
        _ = try await engine.sync()
        await #expect(throws: SyncAdapterError.self) { try await engine.replaceRemoteName(Self.issue) }
        let state = try #require(await setup.storage.loadState())
        #expect(state.listingIssues == [Self.issue])
    }
}

import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// What the adapter left out of a listing reaches the report of the run.
@Suite struct ListingIssueReportTests {
    private struct ReportingAdapter: SyncAdapter {
        let base: InMemorySyncAdapter
        let issues: [ListingIssue]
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
        func listingProblems() async -> [ListingIssue] { issues }
    }

    @Test func runReportsTheIssuesOfTheListing() async throws {
        let clock = TestClock()
        let local = InMemoryLocalStore(clock: clock)
        await local.put("a.md", "a\n")
        let issues = [ListingIssue(kind: .nameNotNFC, name: "cafe\u{301}.md")]
        let engine = SyncEngine(
            local: local,
            adapter: ReportingAdapter(base: InMemorySyncAdapter(server: InMemoryRemoteServer()), issues: issues),
            storage: InMemoryStateStorage(), options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        clock.advance(by: 10)
        let report = try await engine.sync()
        #expect(report.listingIssues == issues)
        #expect(report.listingWasComplete)
    }

    @Test func adapterWithoutIssuesReportsNone() async throws {
        let clock = TestClock()
        let local = InMemoryLocalStore(clock: clock)
        await local.put("a.md", "a\n")
        let engine = SyncEngine(
            local: local, adapter: InMemorySyncAdapter(server: InMemoryRemoteServer()),
            storage: InMemoryStateStorage(), options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
        clock.advance(by: 10)
        let report = try await engine.sync()
        #expect(report.listingIssues.isEmpty)
    }

    @Test func descriptionsKeepTheDiagnosticText() {
        #expect(ListingIssue(kind: .duplicateName, name: "a.md").description == "duplicate name: a.md")
        #expect(ListingIssue(kind: .foreignName, name: "README.txt").description == "README.txt")
    }

    @Test func aRepairedNameStopsBeingReportedByTheNextListing() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        await server.put("README.txt", "readable, not ours")
        _ = try await created.adapter.list(since: nil)
        #expect(await created.adapter.listingProblems() == [ListingIssue(kind: .foreignName, name: "README.txt")])

        await server.remove("README.txt")
        _ = try await created.adapter.list(since: nil)
        #expect(await created.adapter.listingProblems().isEmpty)
        #expect(created.adapter.listingIssues().isEmpty)
    }
}

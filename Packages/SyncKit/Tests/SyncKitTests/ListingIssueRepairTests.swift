import Foundation
import Testing
import VaultKit

@testable import SyncKit

/// A listing issue that was repaired on the server disappears with the next incremental listing that touches it,
/// and one that the listing says nothing about stays.
@Suite struct ListingIssueRepairTests {
    /// An adapter over the in-memory server whose problems the test changes between runs (as a repair on the server).
    private final class Problems: @unchecked Sendable {
        private let lock = NSLock()
        private var value: [ListingIssue] = []
        private var queued: [[ListingIssue]] = []
        private var lists: [String?] = []
        /// Tokens of the listings asked for so far (`nil` for a complete one).
        var tokens: [String?] { lock.withLock { lists } }
        func recordList(_ token: String?) { lock.withLock { lists.append(token) } }
        var current: [ListingIssue] {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }
        /// Answers of the next listings, one each, before ``current`` is used again.
        func enqueue(_ answers: [[ListingIssue]]) { lock.withLock { queued = answers } }
        func next() -> [ListingIssue] { lock.withLock { queued.isEmpty ? value : queued.removeFirst() } }
    }

    private struct Adapter: SyncAdapter {
        let base: InMemorySyncAdapter
        let problems: Problems
        /// Answers every listing as incomplete, as an encrypted store does while a name cannot be opened.
        var neverComplete = false
        var identifier: String { base.identifier }
        var capabilities: SyncCapabilities { base.capabilities }
        func list(since token: String?) async throws -> RemoteListing {
            problems.recordList(token)
            var listing = try await base.list(since: token)
            if neverComplete { listing.isComplete = false }
            return listing
        }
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
        func listingProblems() async -> [ListingIssue] { problems.next() }
    }

    private struct Setup {
        let clock = TestClock()
        let local: InMemoryLocalStore
        let server = InMemoryRemoteServer()
        let storage = InMemoryStateStorage()
        let problems = Problems()

        init() { local = InMemoryLocalStore(clock: clock) }

        func sync(tokens: Bool = true, neverComplete: Bool = false) async throws -> SyncReport {
            let capabilities: SyncCapabilities = tokens ? [.conditionalWrite, .changeToken] : [.conditionalWrite]
            clock.advance(by: 10)
            let base = InMemorySyncAdapter(server: server, capabilities: capabilities)
            let adapter = Adapter(base: base, problems: problems, neverComplete: neverComplete)
            return try await SyncEngine(
                local: local, adapter: adapter, storage: storage,
                options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now }
            ).sync()
        }
    }

    @Test func issueTheChangedPathBelongsToDisappearsAfterTheItemIsRepaired() async throws {
        let setup = Setup()
        await setup.local.put("a.md", "a\n")
        let issue = ListingIssue(kind: .duplicateName, name: "dup.md")
        setup.problems.current = [issue]
        await setup.server.put("dup.md", "x")
        let first = try await setup.sync()
        #expect(first.listingIssues == [issue])

        // The user fixed it on the server: the change list names the path, the adapter no longer reports it.
        setup.problems.current = []
        await setup.server.put("dup.md", "fixed")
        let second = try await setup.sync()
        #expect(second.listingWasComplete)
        #expect(second.listingIssues.isEmpty)
        let state = try #require(await setup.storage.loadState())
        #expect(state.listingIssues == [])
    }

    @Test func issueOfADeletedItemDisappears() async throws {
        let setup = Setup()
        await setup.local.put("a.md", "a\n")
        let issue = ListingIssue(kind: .duplicateName, name: "dup.md")
        setup.problems.current = [issue]
        await setup.server.put("dup.md", "x")
        _ = try await setup.sync()

        setup.problems.current = []
        await setup.server.remove("dup.md")
        let report = try await setup.sync()
        #expect(report.listingIssues.isEmpty)
    }

    @Test func issueTheAdapterReportsAgainIsReplacedByTheCompleteListing() async throws {
        let setup = Setup()
        await setup.local.put("a.md", "a\n")
        let issue = ListingIssue(kind: .nameNotNFC, name: "cafe\u{301}.md")
        setup.problems.current = [issue]
        _ = try await setup.sync()

        // A change list names the raw name that was touched (it was renamed on the server), so the adapter reports
        // it once more; the complete listing that follows shows that nothing is wrong any more.
        setup.problems.enqueue([[issue], []])
        setup.problems.current = []
        await setup.server.put("other.md", "x")
        let report = try await setup.sync()
        #expect(report.listingWasComplete)
        #expect(report.listingIssues.isEmpty)
    }

    @Test func issueTheListingSaysNothingAboutStaysAndKeepsTheListingIncremental() async throws {
        let setup = Setup()
        await setup.local.put("a.md", "a\n")
        let issue = ListingIssue(kind: .unopenableName, name: "lost")
        setup.problems.current = [issue]
        _ = try await setup.sync()

        // Something else changed; the adapter (as an incremental one) does not show the unchanged name.
        setup.problems.current = []
        await setup.server.put("b.md", "b")
        let report = try await setup.sync()
        #expect(!report.listingWasComplete)
        #expect(report.listingIssues == [issue])
    }

    @Test func aListingAskedForWithoutATokenIsNotRepeated() async throws {
        let setup = Setup()
        await setup.local.put("a.md", "a\n")
        let issue = ListingIssue(kind: .unopenableName, name: "lost")
        setup.problems.current = [issue]
        _ = try await setup.sync(tokens: false, neverComplete: true)
        _ = try await setup.sync(tokens: false, neverComplete: true)
        // The store reports the name that cannot be opened every time, yet each run lists the server only once.
        #expect(setup.problems.tokens == [nil, nil])
    }

    @Test func touchedIsDecidedByTheNamesOfTheListing() {
        let duplicate = ListingIssue(kind: .duplicateName, name: "dir/a.md")
        let foreign = ListingIssue(kind: .foreignName, name: "dir/a.md")
        func listing(
            entries: [String] = [], deleted: [String] = [], folders: [String] = []
        ) -> RemoteListing {
            RemoteListing(
                entries: entries.map { RemoteFileInfo(path: $0, version: "v1", size: 1) }, deleted: deleted,
                isComplete: false, completeFolders: folders)
        }
        #expect(ListingIssue.touched([duplicate], by: listing(entries: ["dir/a.md"]), seen: []))
        #expect(ListingIssue.touched([duplicate], by: listing(deleted: ["dir"]), seen: []))
        #expect(ListingIssue.touched([duplicate], by: listing(folders: ["dir"]), seen: []))
        #expect(ListingIssue.touched([foreign], by: listing(), seen: [foreign]))
        let colliding = ListingIssue(kind: .nameNotNFC, name: "cafe\u{301}.md", collidesWith: "caf\u{E9}.md")
        let reportedAgain = ListingIssue(kind: .nameNotNFC, name: colliding.name)
        #expect(ListingIssue.touched([colliding], by: listing(), seen: [reportedAgain]))
        #expect(!ListingIssue.touched([duplicate], by: listing(entries: ["dir/b.md"], deleted: ["other"]), seen: []))
        // Opaque names are no paths: a change of a file of the same spelling does not touch them.
        #expect(!ListingIssue.touched([foreign], by: listing(entries: ["dir/a.md"]), seen: []))
    }
}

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

    @Test func markingCollisionsNamesTheComposedFileOnlyWhenItIsKept() {
        let issues = [
            ListingIssue(kind: .nameNotNFC, name: "cafe\u{301}.md"),
            ListingIssue(kind: .nameNotNFC, name: "tea\u{301}.md"),
            ListingIssue(kind: .foreignName, name: "caf\u{E9}.md"),
        ]
        let marked = ListingIssue.markingCollisions(issues, keptPaths: ["caf\u{E9}.md"])
        #expect(marked[0].collidesWith == "caf\u{E9}.md")
        #expect(marked[1].collidesWith == nil)
        #expect(marked[2].collidesWith == nil)
        #expect(marked[0].description == "name not in NFC on the server, collides with caf\u{E9}.md: cafe\u{301}.md")
    }

    @Test func aChangeListingKeepsWhatIsKnownAboutACollision() {
        let known = [ListingIssue(kind: .nameNotNFC, name: "a\u{301}", collidesWith: "\u{E1}")]
        let seen = [ListingIssue(kind: .nameNotNFC, name: "a\u{301}")]
        #expect(ListingIssue.updated(known, with: seen, complete: false) == known)
        #expect(ListingIssue.updated(seen, with: known, complete: false) == known)
        #expect(ListingIssue.updated(known, with: seen, complete: true) == seen)
    }

    @Test func issuesFromAnOlderStateStillDecode() throws {
        let old = Data(#"{"kind":"nameNotNFC","name":"a"}"#.utf8)
        let decoded = try JSONDecoder().decode(ListingIssue.self, from: old)
        #expect(decoded == ListingIssue(kind: .nameNotNFC, name: "a"))
        let round = try JSONDecoder().decode(
            ListingIssue.self,
            from: JSONEncoder().encode(ListingIssue(kind: .nameNotNFC, name: "a", collidesWith: "b")))
        #expect(round.collidesWith == "b")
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

    @Test func manyForeignFilesDoNotHideAnUnopenableName() async throws {
        let server = InMemoryRemoteServer()
        let created = try await createVault(on: server)
        for index in 0..<150 { await server.put("other-\(String(format: "%03d", index)).txt", "x") }
        // The right shape of a name of this vault for another parent: it does not open.
        let leaf = try VaultCrypto.encryptComponent("Dir", parent: "", key: created.key)
        let lost = "\(try VaultCrypto.encryptComponent("Other", parent: "", key: created.key))/\(leaf)"
        await server.put(lost, "x")
        _ = try await created.adapter.list(since: nil)
        let problems = await created.adapter.listingProblems()
        #expect(problems.contains { $0.kind == .unopenableName && $0.name == lost })
        #expect(problems.filter { $0.kind == .foreignName }.count == 150)
    }

    // MARK: The issues live as long as the cursor

    private func engine(
        _ local: InMemoryLocalStore, server: InMemoryRemoteServer, storage: InMemoryStateStorage,
        issues: [ListingIssue], clock: TestClock
    ) -> SyncEngine {
        let base = InMemorySyncAdapter(server: server, capabilities: [.conditionalWrite, .changeToken])
        return SyncEngine(
            local: local, adapter: ReportingAdapter(base: base, issues: issues), storage: storage,
            options: SyncOptions(deviceName: "Mac"), clock: { [clock] in clock.now })
    }

    @Test func updatedKeepsWhatAnIncrementalListingDoesNotShowAndReplacesItOnACompleteOne() {
        let old = [ListingIssue(kind: .nameNotNFC, name: "a")]
        let new = [ListingIssue(kind: .duplicateName, name: "b")]
        #expect(ListingIssue.updated(old, with: new, complete: true) == new)
        #expect(ListingIssue.updated(old, with: new, complete: false) == old + new)
        #expect(ListingIssue.updated(old, with: old, complete: false) == old)
        #expect(ListingIssue.updated(old, with: [], complete: false) == old)
        #expect(ListingIssue.updated(old, with: [], complete: true).isEmpty)
    }

    @Test func issueSurvivesARestartThatResumesTheSavedCursor() async throws {
        let clock = TestClock()
        let local = InMemoryLocalStore(clock: clock)
        await local.put("a.md", "a\n")
        let server = InMemoryRemoteServer()
        let storage = InMemoryStateStorage()
        let issue = ListingIssue(kind: .nameNotNFC, name: "cafe\u{301}.md")
        clock.advance(by: 10)
        let first = try await engine(local, server: server, storage: storage, issues: [issue], clock: clock).sync()
        #expect(first.listingIssues == [issue])

        // A new engine over the same state resumes the cursor: its listing is incremental and does not show the
        // unchanged name again.
        clock.advance(by: 10)
        let second = try await engine(local, server: server, storage: storage, issues: [], clock: clock).sync()
        #expect(!second.listingWasComplete)
        #expect(second.listingIssues == [issue])
    }

    @Test func issueThatIsGoneFromACompleteListingDisappears() async throws {
        let clock = TestClock()
        let local = InMemoryLocalStore(clock: clock)
        await local.put("a.md", "a\n")
        let server = InMemoryRemoteServer()
        let storage = InMemoryStateStorage()
        let issue = ListingIssue(kind: .unopenableName, name: "x")
        clock.advance(by: 10)
        _ = try await engine(local, server: server, storage: storage, issues: [issue], clock: clock).sync()

        // Without the cursor (it expired, the scope changed) everything is listed.
        var state = try #require(await storage.loadState())
        state.remoteToken = nil
        state.remoteTokenScope = nil
        try await storage.saveState(state)
        clock.advance(by: 10)
        let report = try await engine(local, server: server, storage: storage, issues: [], clock: clock).sync()
        #expect(report.listingWasComplete)
        #expect(report.listingIssues.isEmpty)
    }

    @Test func stateWithoutRecordedIssuesListsEverythingOnce() async throws {
        let clock = TestClock()
        let local = InMemoryLocalStore(clock: clock)
        await local.put("a.md", "a\n")
        let server = InMemoryRemoteServer()
        let storage = InMemoryStateStorage()
        clock.advance(by: 10)
        _ = try await engine(local, server: server, storage: storage, issues: [], clock: clock).sync()
        var state = try #require(await storage.loadState())
        #expect(state.remoteToken != nil)
        state.listingIssues = nil  // as written by a version that did not record them
        try await storage.saveState(state)

        clock.advance(by: 10)
        let report = try await engine(local, server: server, storage: storage, issues: [], clock: clock).sync()
        #expect(report.listingWasComplete)
        let after = try #require(await storage.loadState())
        #expect(after.listingIssues == [])
    }

    @Test func stateFormatKeepsIssuesAndReadsOldStateWithoutThem() throws {
        let issue = ListingIssue(kind: .foreignName, name: "README.txt")
        let state = SyncState(remoteToken: "7", entries: [:], listingIssues: [issue])
        let decoded = try JSONDecoder().decode(SyncState.self, from: JSONEncoder().encode(state))
        #expect(decoded.listingIssues == [issue])
        let old = Data(#"{"formatVersion":1,"remoteToken":"7","entries":{}}"#.utf8)
        let decodedOld = try JSONDecoder().decode(SyncState.self, from: old)
        #expect(decodedOld.listingIssues == nil)
    }

    @Test func issueOfAPathTheFilterExcludesIsNotReported() async throws {
        let clock = TestClock()
        let local = InMemoryLocalStore(clock: clock)
        await local.put("a.md", "a\n")
        let ignored = ListingIssue(kind: .nameNotNFC, name: ".note62/workspace-cafe\u{301}.json")
        let real = ListingIssue(kind: .nameNotNFC, name: "cafe\u{301}.md")
        let opaque = ListingIssue(kind: .foreignName, name: ".note62/workspace-x.json")
        clock.advance(by: 10)
        let report = try await engine(
            local, server: InMemoryRemoteServer(), storage: InMemoryStateStorage(), issues: [ignored, real, opaque],
            clock: clock
        ).sync()
        #expect(report.listingIssues == [real, opaque])
    }

    @Test func issueInAFolderTheVaultIgnoresIsNotReported() async throws {
        let clock = TestClock()
        let local = InMemoryLocalStore(clock: clock, ignoring: ["private"])
        await local.put("a.md", "a\n")
        let ignored = ListingIssue(kind: .duplicateName, name: "private/cafe\u{301}.md")
        let real = ListingIssue(kind: .nameNotNFC, name: "open/cafe\u{301}.md")
        clock.advance(by: 10)
        let report = try await engine(
            local, server: InMemoryRemoteServer(), storage: InMemoryStateStorage(), issues: [ignored, real],
            clock: clock
        ).sync()
        #expect(report.listingIssues == [real])
    }

    @Test func namesInAnIgnoredFolderThatDifferOnlyInCaseAreNotReportedAsCollisions() async throws {
        let clock = TestClock()
        let local = InMemoryLocalStore(clock: clock, ignoring: ["private"])
        await local.put("a.md", "a\n")
        let server = InMemoryRemoteServer()
        await server.put("private/A.md", "x")
        await server.put("private/a.md", "y")
        clock.advance(by: 10)
        let report = try await engine(
            local, server: server, storage: InMemoryStateStorage(), issues: [], clock: clock
        ).sync()
        #expect(report.collisions.isEmpty)
    }

    @Test func issueOfAnIgnoredPathComesBackWhenTheRuleIsRemovedAndTheCursorIsKept() async throws {
        let clock = TestClock()
        let server = InMemoryRemoteServer()
        let storage = InMemoryStateStorage()
        let issue = ListingIssue(kind: .nameNotNFC, name: "private/cafe\u{301}.md")
        let ignoring = InMemoryLocalStore(clock: clock, ignoring: ["private"])
        await ignoring.put("a.md", "a\n")
        clock.advance(by: 10)
        let first = try await engine(ignoring, server: server, storage: storage, issues: [issue], clock: clock).sync()
        #expect(first.listingIssues.isEmpty)

        // The rule is gone; the listing is incremental and does not show the unchanged name.
        let open = InMemoryLocalStore(clock: clock)
        await open.put("a.md", "a\n")
        clock.advance(by: 10)
        let second = try await engine(open, server: server, storage: storage, issues: [], clock: clock).sync()
        #expect(!second.listingWasComplete)
        #expect(second.listingIssues == [issue])
    }
}

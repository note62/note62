import AgentKit
import Foundation
import Testing

@testable import SharedUI
@testable import SyncKit

@MainActor
@Suite struct RemoteAgentStatusTests {
    // MARK: The states of the link

    @Test func everyStateOfTheLinkHasAStatusOfThePanel() {
        #expect(RemoteAgentStatus(.idle) == .idle)
        #expect(RemoteAgentStatus(.connecting(attempt: 2)) == .connecting(attempt: 2))
        #expect(RemoteAgentStatus(.connected) == .connected)
        #expect(
            RemoteAgentStatus(.reconnecting(attempt: 3, retryIn: 2.2, reason: .unreachable))
                == .reconnecting(attempt: 3, retryIn: 3, reason: .unreachable))
        #expect(RemoteAgentStatus(.disconnected(.connectionLost)) == .disconnected(.connectionLost))
        #expect(
            RemoteAgentStatus(.authenticationFailed(.rejected(status: 401)))
                == .refused(.authentication(.rejected(status: 401))))
        #expect(RemoteAgentStatus(.failed(.missingCapabilities)) == .refused(.notIsolated))
        // The end of the link says nothing new: the panel keeps what it showed.
        #expect(RemoteAgentStatus(.ended) == nil)
    }

    @Test func aFailureThatCannotBeMendedByTryingAgainIsSortedByWhatThePersonCanDo() {
        #expect(RemoteAgentIssue(.rejected(status: 404)) == .notOffered)
        #expect(RemoteAgentIssue(.rejected(status: 426)) == .incompatible)
        #expect(RemoteAgentIssue(.unsupportedProtocol) == .incompatible)
        #expect(RemoteAgentIssue(.missingCapabilities) == .notIsolated)
        #expect(RemoteAgentIssue(.closed(code: 4_500)) == .agentNotStarted)
        #expect(RemoteAgentIssue(.rejected(status: 502)) == .failure(.rejected(status: 502)))
        #expect(RemoteAgentIssue(.closed(code: 1_001)) == .failure(.closed(code: 1_001)))
    }

    @Test func theErrorsOfTheLinkAreSortedToo() {
        #expect(
            RemoteAgentIssue(ACPRemoteLinkError.authenticationFailed(.missingToken)) == .authentication(.missingToken))
        #expect(RemoteAgentIssue(ACPRemoteLinkError.failed(.rejected(status: 404))) == .notOffered)
        #expect(RemoteAgentIssue(ACPRemoteLinkError.ended) == nil)
        #expect(RemoteAgentIssue(CancellationError()) == nil)
    }

    @Test func theSettingsAreOfferedWhereTheyCanHelp() {
        #expect(RemoteAgentIssue.authentication(.missingToken).needsSettings)
        #expect(RemoteAgentIssue.authentication(.rejected(status: 401)).needsSettings)
        #expect(RemoteAgentIssue.invalidAddress(.malformed).needsSettings)
        #expect(RemoteAgentIssue.notOffered.needsSettings)
        #expect(!RemoteAgentIssue.notIsolated.needsSettings)
        #expect(!RemoteAgentIssue.sessionEnded.needsSettings)
        #expect(!RemoteAgentIssue.failure(.unreachable).needsSettings)
    }

    // MARK: Words

    @Test func everyIssueAndStatusHasAnOwnLine() {
        let issues: [RemoteAgentIssue] = [
            .invalidAddress(.malformed), .authentication(.missingToken), .authentication(.invalidToken),
            .authentication(.rejected(status: 401)), .authentication(.rejected(status: 403)), .notOffered,
            .notIsolated, .incompatible, .agentNotStarted, .failure(.unreachable), .failure(.noGreeting),
            .failure(.connectionLost), .sessionEnded,
        ]
        let lines = issues.map(RemoteAgentText.issue)
        #expect(lines.allSatisfy { !$0.isEmpty })
        #expect(Set(lines).count == lines.count)
        let statuses: [RemoteAgentStatus] = [
            .connecting(attempt: 1), .connecting(attempt: 3),
            .reconnecting(attempt: 1, retryIn: 4, reason: .unreachable),
            .disconnected(.connectionLost), .refused(.notIsolated),
        ]
        #expect(statuses.allSatisfy { RemoteAgentText.status($0)?.isEmpty == false })
        #expect(RemoteAgentText.status(.idle) == nil)
        #expect(RemoteAgentText.status(.connected) == nil)
    }

    @Test func aRevokedTokenAndAServerThatOffersNothingAreToldApart() {
        let revoked = RemoteAgentText.issue(.authentication(.rejected(status: 401)))
        let forbidden = RemoteAgentText.issue(.authentication(.rejected(status: 403)))
        #expect(revoked != forbidden)
        #expect(RemoteAgentText.issue(.notOffered) != RemoteAgentText.issue(.failure(.rejected(status: 502))))
        #expect(
            RemoteAgentText.status(.reconnecting(attempt: 2, retryIn: 5, reason: .unreachable))?.contains("5") == true)
    }

    // MARK: The model that follows the link

    @Test func theConnectionShowsTheStatesOfTheLinkItFollows() async throws {
        let connector = PanelConnector()
        connector.answer { $0.reject(status: 401) }
        let link = ACPRemoteLink(
            endpoint: try ACPRemoteEndpoint(address: panelRemoteAddress), token: { panelRemoteToken },
            connector: connector)
        let connection = RemoteAgentConnection()
        connection.follow(link)
        await #expect(throws: ACPRemoteLinkError.authenticationFailed(.rejected(status: 401))) { try await link.open() }
        #expect(await eventually { connection.status == .refused(.authentication(.rejected(status: 401))) })
        // Closing the link ends its states, but what was shown stays.
        await link.close()
        try await Task.sleep(for: .milliseconds(100))
        #expect(connection.status == .refused(.authentication(.rejected(status: 401))))
        connection.reset()
        #expect(connection.status == .idle)
        connection.show(.invalidAddress(.insecure))
        #expect(connection.status == .refused(.invalidAddress(.insecure)))
    }

    // MARK: What the synchronization brought

    @Test func aRunOfTheSynchronizationNamesWhatTheServerChanged() {
        var report = SyncReport()
        report.downloaded = ["A.md", "B.md"]
        report.merged = ["B.md", "C.md"]
        report.deletedLocal = ["D.md"]
        report.moved = [
            SyncReport.Move(from: "E.md", to: "F.md"), SyncReport.Move(from: "L.md", to: "M.md", wasUploaded: true),
        ]
        report.conflicts = [SyncReport.Conflict(path: "G.md", copyPath: "G (conflict).md")]
        report.uploaded = ["Mine.md"]
        let pull = SyncPull(report)
        #expect(pull.paths == ["A.md", "B.md", "C.md", "D.md", "F.md", "E.md", "G (conflict).md"])
        #expect(!pull.wasReset)
        report.stateWasReset = true
        #expect(SyncPull(report).wasReset)
        #expect(SyncPull(SyncReport()).isEmpty)
    }

    @Test func whatARunDidOnTheServerIsNotAChangeFromItButMakesACopyOutOfDate() {
        var report = SyncReport()
        report.uploaded = ["Mine.md"]
        report.deletedRemote = ["Gone.md"]
        report.moved = [SyncReport.Move(from: "L.md", to: "M.md", wasUploaded: true)]
        report.merged = ["Both.md"]
        report.conflicts = [SyncReport.Conflict(path: "Clash.md", copyPath: "Clash (conflict).md")]
        let pull = SyncPull(report)
        #expect(pull.uploaded == ["Mine.md", "Gone.md", "L.md", "M.md", "Both.md", "Clash.md"])
        #expect(!pull.paths.contains("Gone.md") && !pull.paths.contains("M.md") && !pull.paths.contains("Mine.md"))
    }

    @Test func theFeedTellsEveryListenerAboutTheRunsThatEndAfterItStarted() async {
        let feed = SyncReportFeed()
        feed.publish(SyncPull(paths: ["Before.md"]))
        let first = feed.stream()
        let second = feed.stream()
        feed.publish(SyncPull(paths: ["A.md"]))
        feed.publish(SyncPull(paths: []))
        var one = first.makeAsyncIterator()
        var two = second.makeAsyncIterator()
        #expect(await one.next() == SyncPull(paths: ["A.md"]))
        #expect(await one.next() == SyncPull(paths: []))
        #expect(await two.next() == SyncPull(paths: ["A.md"]))
    }
}

@Suite struct RemoteChangeTrackerTests {
    private func pull(_ paths: String...) -> SyncPull { SyncPull(paths: paths) }

    @Test func nothingIsTakenWhileNoRemoteTurnIsRunning() {
        var tracker = RemoteChangeTracker()
        #expect(tracker.runEnded(pull("A.md")) == nil)
        #expect(tracker.phase == .idle)
    }

    @Test func theRunsDuringATurnAreTakenAndTheEmptyOnesCountForNothing() {
        var tracker = RemoteChangeTracker()
        tracker.turnStarted()
        #expect(tracker.runEnded(pull("A.md")) == pull("A.md"))
        #expect(tracker.runEnded(SyncPull(paths: [])) == nil)
        #expect(tracker.runEnded(pull("B.md")) == pull("B.md"))
        #expect(tracker.phase == .turn)
    }

    @Test func twoRunsAfterTheEndOfTheTurnAreTakenAndThenTheTrackerStopsListening() {
        var tracker = RemoteChangeTracker()
        tracker.turnStarted()
        tracker.turnEnded()
        #expect(tracker.phase == .settling(passesLeft: 2))
        // The run that was going when the turn ended may not have seen the agent's changes: an empty one is no end.
        #expect(tracker.runEnded(SyncPull(paths: [])) == nil)
        #expect(tracker.phase == .settling(passesLeft: 1))
        #expect(tracker.runEnded(pull("A.md")) == pull("A.md"))
        #expect(tracker.phase == .idle)
        #expect(tracker.runEnded(pull("Other device.md")) == nil)
    }

    @Test func aNewMessageListensAgainAndTheEndOfAnIdleTurnChangesNothing() {
        var tracker = RemoteChangeTracker()
        tracker.turnEnded()
        #expect(tracker.phase == .idle)
        tracker.turnStarted()
        tracker.turnEnded()
        tracker.turnStarted()
        #expect(tracker.phase == .turn)
        tracker.reset()
        #expect(tracker.runEnded(pull("A.md")) == nil)
    }

    @Test func aRunThatLostItsStateIsTakenEvenWithoutPaths() {
        var tracker = RemoteChangeTracker()
        tracker.turnStarted()
        let reset = SyncPull(paths: [], wasReset: true)
        #expect(tracker.runEnded(reset) == reset)
    }
}

@Suite struct SyncReadinessReasonsTests {
    private func report(_ edit: (inout SyncReport) -> Void) -> SyncReport {
        var report = SyncReport()
        edit(&report)
        return report
    }

    @Test func everyReasonAFileIsNotOnTheServerBlocksAMessageAboutIt() {
        let reports = [
            report { $0.failed = [SyncReport.Failure(path: "Failed.md", message: "x")] },
            report { $0.collisions = [["A.md", "a.md"]] },
            report { $0.skipped = ["Big.md"] },
            report { $0.deferred = ["Racy.md"] },
            report { $0.conflicts = [SyncReport.Conflict(path: "Clash.md", copyPath: "Clash (conflict).md")] },
        ]
        let left = SyncReadiness.unsynchronized(in: reports)
        #expect(left == ["Failed.md", "A.md", "a.md", "Big.md", "Racy.md", "Clash.md"])
        for path in left { #expect(!SyncReadiness.failedFiles(left).allows(note: path)) }
        #expect(SyncReadiness.failedFiles(left).allows(note: "Fine.md"))
    }

    @Test func aFileThatALaterRunDidPutOnTheServerDoesNotBlock() {
        let reports = [
            report { $0.deferred = ["Racy.md"] },
            report { $0.uploaded = ["Racy.md"] },
        ]
        #expect(SyncReadiness.unsynchronized(in: reports).isEmpty)
    }

    @Test func aCleanRunLeavesNothing() {
        #expect(SyncReadiness.unsynchronized(in: [SyncReport()]).isEmpty)
    }
}

enum TransferTiming: CaseIterable {
    case neverTransferred, transferredInTheSameReport, transferredInALaterReport
}

@Suite struct SyncReadinessTimingTests {
    @Test(arguments: NotSyncedReason.allCases, TransferTiming.allCases)
    func aTransferClearsAReasonOnlyWhereItReallyPutTheFileOnTheServer(
        reason: NotSyncedReason, timing: TransferTiming
    ) {
        var first = reason.report("A.md")
        var reports: [SyncReport]
        switch timing {
        case .neverTransferred:
            reports = [first]
        case .transferredInTheSameReport:
            first.uploaded = ["A.md"]
            reports = [first]
        case .transferredInALaterReport:
            var later = SyncReport()
            later.uploaded = ["A.md", "a.md"]  // a case group is cleared when its files are
            reports = [first, later]
        }
        let blocked = !SyncReadiness.unsynchronized(in: reports).isEmpty
        switch (reason, timing) {
        case (_, .transferredInALaterReport): #expect(!blocked)
        // The engine keeps the local version of a conflict, uploads it and saves the server's version as a copy.
        case (.conflict, .transferredInTheSameReport): #expect(!blocked)
        default: #expect(blocked)
        }
    }

    @Test func aConflictThatARealEngineResolvedByUploadingTheLocalVersionDoesNotBlock() async throws {
        let server = InMemoryRemoteServer()
        let clock = SyncKit.TestClock()
        let now: @Sendable () -> Double = { clock.now }
        let phoneLocal = InMemoryLocalStore(clock: clock)
        let macLocal = InMemoryLocalStore(clock: clock)
        let phone = SyncEngine(
            local: phoneLocal, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: "Phone"), clock: now)
        let mac = SyncEngine(
            local: macLocal, adapter: InMemorySyncAdapter(server: server), storage: InMemoryStateStorage(),
            options: SyncOptions(deviceName: "Mac"), clock: now)
        let path = "Notes/a.md"
        await macLocal.put(path, Data("a\nb\nc\n".utf8))
        clock.advance(by: 10)
        _ = try await mac.sync()
        _ = try await phone.sync()
        await macLocal.put(path, Data("a\nMAC\nc\n".utf8))
        await phoneLocal.put(path, Data("a\nPHONE\nc\n".utf8))
        clock.advance(by: 10)
        _ = try await mac.sync()
        clock.advance(by: 10)
        let report = try await phone.sync()
        // Overlapping edits: the report names the conflict and the upload of the local version of the same note.
        #expect(report.conflicts.map(\.path) == [path])
        #expect(report.uploaded.contains(path))
        #expect(SyncReadiness.unsynchronized(in: [report]).isEmpty)
        #expect(SyncReadiness.failedFiles(SyncReadiness.unsynchronized(in: [report])).allows(note: path))
    }
}

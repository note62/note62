import Foundation
import Testing
import VaultKit

@testable import AgentKit
@testable import SharedUI
@testable import SyncKit

// MARK: What a message attaches: the context changes between messages

enum NotSyncedReason: CaseIterable {
    case failed, collision, skipped, deferred, conflict

    /// What a synchronization that leaves `path` off the server for this reason reports.
    func report(_ path: String) -> SyncReport {
        var report = SyncReport()
        switch self {
        case .failed: report.failed = [SyncReport.Failure(path: path, message: "x")]
        case .collision: report.collisions = [[path, path.lowercased()]]
        case .skipped: report.skipped = [path]
        case .deferred: report.deferred = [path]
        case .conflict: report.conflicts = [SyncReport.Conflict(path: path, copyPath: path + " (conflict)")]
        }
        return report
    }
}

enum AttachedKind: CaseIterable {
    case currentNote, selection, mentionedNote

    func context(_ path: String) -> AgentContext {
        switch self {
        case .currentNote: AgentContext(currentNote: path)
        case .selection: AgentContext(selection: AgentContext.Selection(path: path, text: "x"))
        case .mentionedNote: AgentContext(attachedNotes: [path])
        }
    }
}

@MainActor
@Suite struct RemoteAttachedContextTests {
    @Test(arguments: NotSyncedReason.allCases, AttachedKind.allCases)
    func aNoteThatIsNotOnTheServerIsNeverAttachedToAMessage(reason: NotSyncedReason, kind: AttachedKind) async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let left = SyncReadiness.unsynchronized(in: [reason.report("Secret/Plan.md")])
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { .failedFiles(left) })
        setup.connector.serve(ScriptedACPAgent([[.text("About A.")]]))
        setup.panel.selectBackend(.remote(setup.agentID))
        // A message about a note that is on the server goes through.
        #expect(await setup.ask("A"))
        #expect(setup.answers == ["About A."])
        // The connection is current (nothing changed), and what is attached now is checked against what it knows.
        #expect(setup.panel.acp.remote.freshness.isCurrent)
        #expect(blocks(setup.panel, kind.context("Secret/Plan.md")))
        #expect(!blocks(setup.panel, kind.context("Garden.md")))
        #expect(!blocks(setup.panel, AgentContext()))
    }

    @Test func switchingToANoteThatIsNotOnTheServerBlocksTheNextMessageAndRetryAsWell() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { .failedFiles(["Secret/Plan.md"]) })
        setup.connector.serve(ScriptedACPAgent([[.text("About Garden.")], [.text("About Garden again.")]]))
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote?.path == "Garden.md" })
        setup.panel.refreshContext()
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("One"))
        // The person switches to the other note without touching a file.
        setup.session.open("Secret/Plan.md")
        #expect(await eventually { setup.session.openNote?.path == "Secret/Plan.md" })
        setup.panel.refreshContext()
        #expect(await setup.ask("Two"))
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        #expect(setup.connector.requests.count == 1)
        let failureID = try #require(setup.panel.entries.last?.id)
        #expect(setup.panel.canRetry(failure: failureID))
        setup.panel.retryLastMessage()
        #expect(await eventually { !setup.panel.isRunning })
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        #expect(setup.answers == ["About Garden."])
        // Back on the note that is there: the same connection answers.
        setup.session.open("Garden.md")
        #expect(await eventually { setup.session.openNote?.path == "Garden.md" })
        setup.panel.refreshContext()
        #expect(await setup.ask("Three"))
        #expect(setup.answers.last == "About Garden again.")
        #expect(setup.connector.requests.count == 1)
    }

    private func blocks(_ panel: AgentPanelModel, _ context: AgentContext) -> Bool {
        do {
            try panel.checkContextIsOnServer(context)
            return false
        } catch {
            return true
        }
    }
}

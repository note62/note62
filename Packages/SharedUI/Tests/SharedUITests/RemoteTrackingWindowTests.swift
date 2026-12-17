import Foundation
import Testing
import VaultKit

@testable import AgentKit
@testable import SharedUI
@testable import SyncKit

/// Every way a message reaches a remote agent.
enum SendPath: CaseIterable {
    /// The first message: a new connection.
    case firstMessage
    /// "Try again" after a start that failed: a new connection.
    case retry
    /// A later message on an open connection whose copy is the vault (no synchronization, no new connection).
    case reusedConnection
    /// A later message whose synchronization brings changes, so the connection is made again.
    case renewedConnection
}

/// What the synchronizations before a message saw: the state of the window that follows the agent's changes at the
/// time of each one.
@MainActor
private final class SyncProbe {
    var windowWasClosed: [Bool] = []
}

@MainActor
@Suite struct RemoteTrackingWindowTests {
    /// Sends a message on `path` where the synchronization before the prompt brings `Garden.md` from another device
    /// and ends as `ending`. The reused connection does not synchronize (its copy is current): there the message
    /// that is not sent is one whose note the copy lacks.
    private func send(
        _ path: SendPath, ending: SyncReadiness, setup: RemoteSetup, probe: SyncProbe
    ) async throws {
        let feed = SyncReportFeed()
        let calls = CallCountBox()
        let panel = setup.panel
        let bringsChanges = path != .reusedConnection
        // The calls before the one that matters: the retry fails once first, the later messages connect once first.
        let lead: [SyncReadiness]
        switch path {
        case .firstMessage: lead = []
        case .retry: lead = [.failed]
        case .reusedConnection: lead = [ending == .ready ? .ready : .failedFiles(["Secret/Plan.md"])]
        case .renewedConnection: lead = [.ready]
        }
        panel.attachSyncRuns(
            feed.stream(),
            syncPending: {
                probe.windowWasClosed.append(panel.acp.remote.tracker.phase == .idle)
                calls.count += 1
                let isLead = calls.count <= lead.count
                if !isLead && bringsChanges {
                    let before = panel.acp.remote.freshness.generation
                    feed.publish(SyncPull(paths: ["Garden.md"]))
                    // The panel takes the report from the stream on the main actor, a moment after it is published.
                    // The connection that begins with this synchronization counts it as part of its own copy only
                    // while the synchronization is still going on, so the test lets the panel take it first (the way
                    // a real run is over only after the panel has seen what it reported). Without it, a loaded
                    // machine took the report later, the panel took the vault for changed again and connected a
                    // second time, to a server the test had not prepared.
                    #expect(await eventually { panel.acp.remote.freshness.generation > before })
                }
                return isLead ? lead[calls.count - 1] : ending
            })
        setup.connector.serve(ScriptedACPAgent([[.text("One.")], [.text("Two.")]]))
        panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("One"))
        switch path {
        case .firstMessage:
            break
        case .retry:
            let failureID = try #require(panel.entries.last?.id)
            #expect(panel.canRetry(failure: failureID))
            panel.retryLastMessage()
            #expect(await eventually { !panel.isRunning })
        case .reusedConnection, .renewedConnection:
            // The first turn is over and its window has taken its passes.
            for _ in 0..<RemoteChangeTracker.settlePasses { feed.publish(SyncPull(paths: [])) }
            #expect(await eventually { panel.acp.remote.tracker.phase == .idle })
            if path == .renewedConnection {
                // The copy is out of date now: the message synchronizes and connects again.
                panel.noteVaultChange()
                setup.connector.serve(ScriptedACPAgent([[.text("Two.")]]))
            } else if ending != .ready {
                setup.session.open("Secret/Plan.md")
                #expect(await eventually { setup.session.openNote?.path == "Secret/Plan.md" })
                panel.refreshContext()
            }
            #expect(await setup.ask("Two"))
        }
        for _ in 0..<5 { await Task.yield() }
    }

    @Test(arguments: SendPath.allCases)
    func whatIsBroughtBeforeThePromptIsNeverShownAsTheAgentsWork(path: SendPath) async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let probe = SyncProbe()
        try await send(path, ending: .ready, setup: setup, probe: probe)
        #expect(setup.changedPaths.isEmpty)
        #expect(!probe.windowWasClosed.isEmpty)
        #expect(!probe.windowWasClosed.contains(false))
        #expect(setup.failures.isEmpty)
        #expect(setup.answers.count == (path == .firstMessage || path == .retry ? 1 : 2))
    }

    @Test(arguments: SendPath.allCases)
    func aMessageThatIsNotSentLeavesNeitherACardNorAnOpenWindow(path: SendPath) async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let probe = SyncProbe()
        let ending = SyncReadiness.failed
        try await send(path, ending: ending, setup: setup, probe: probe)
        #expect(setup.failures.last == .remoteLink(.notSynchronized))
        #expect(setup.changedPaths.isEmpty)
        #expect(setup.panel.acp.remote.tracker.phase == .idle)
        #expect(!probe.windowWasClosed.contains(false))
        // Nothing reached a server after the failed synchronization.
        let connections = path == .reusedConnection || path == .renewedConnection ? 1 : 0
        #expect(setup.connector.requests.count == connections)
    }
}

@MainActor
private final class CallCountBox {
    var count = 0
}

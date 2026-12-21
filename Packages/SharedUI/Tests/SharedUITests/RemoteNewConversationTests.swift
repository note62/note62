import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI
@testable import SyncKit

/// The "+" of the header starts a conversation with a remote agent the same way as any other choice, and the first
/// message goes through the synchronization and the check of the target like every message to a remote agent.
@MainActor
@Suite struct RemoteNewConversationTests {
    @Test func theNewConversationMenuOffersTheRemoteAgents() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let choices = setup.panel.startChoices { _ in false }
        #expect(choices.contains(.remote(setup.agentID)))
        #expect(setup.panel.startOffer(isFound: { _ in false }) == .start(.remote(setup.agentID)))
        setup.panel.startConversation(with: .remote(setup.agentID))
        #expect(setup.panel.backend == .remote(setup.agentID))
        #expect(setup.panel.isCurrent(.remote(setup.agentID)))
    }

    @Test func aRemoteAgentThatIsSwitchedOffIsNotOffered() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.settings.setAgent(AgentChoiceKey.remote(setup.agentID), enabled: false)
        #expect(!setup.panel.startChoices { _ in true }.contains(.remote(setup.agentID)))
    }

    @Test func theFirstMessageOfAConversationStartedWithThePlusSynchronizesBeforeConnecting() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        let order = Events()
        setup.panel.attachSyncRuns(
            SyncReportFeed().stream(),
            syncPending: {
                order.note("sync")
                return .ready
            })
        setup.connector.serve(ScriptedACPAgent([[.text("One.")]]))
        setup.connector.onFirstConnect { order.note("connect") }
        setup.panel.startConversation(with: .remote(setup.agentID))
        #expect(await setup.ask("Look"))
        #expect(order.events == ["sync", "connect"])
        #expect(setup.answers == ["One."])
        // A second conversation started the same way is a new connection with a new synchronization, to the same target.
        setup.connector.serve(ScriptedACPAgent([[.text("Two.")]]))
        setup.panel.startConversation(with: .remote(setup.agentID))
        #expect(await setup.ask("Again"))
        #expect(setup.connector.requests.count == 2)
        #expect(order.events.filter { $0 == "sync" }.count == 2)
        #expect(setup.answers == ["Two."])
    }

    @Test func aConversationStartedWithThePlusDoesNotConnectWhenTheSynchronizationFails() async throws {
        let setup = try await RemoteSetup.make()
        defer { setup.finish() }
        setup.panel.attachSyncRuns(SyncReportFeed().stream(), syncPending: { .notRun })
        setup.panel.startConversation(with: .remote(setup.agentID))
        #expect(await setup.ask("Look"))
        #expect(setup.failures == [.remoteLink(.notSynchronized)])
        #expect(setup.connector.requests.isEmpty)
        #expect(setup.panel.acp.remote.tracker.phase == .idle)
    }
}

private final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    var events: [String] { lock.withLock { seen } }
    func note(_ event: String) { lock.withLock { seen.append(event) } }
}

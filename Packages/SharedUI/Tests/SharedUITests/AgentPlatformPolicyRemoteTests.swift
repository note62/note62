import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// Remote ACP agents in the iOS sheet (docs/09, "iPhone a iPad"): the platform offers them, because a device only
/// keeps a connection to the server and starts no process.
@MainActor
@Suite struct AgentPlatformPolicyRemoteTests {
    @Test func iOSOffersARemoteAgentButNoLocalOne() async throws {
        let setup = try await RemoteSetup.make(sandboxed: true)
        defer { setup.finish() }
        #expect(AgentPlatformPolicy.iOS.offers(AgentBackend.remote(setup.agentID)))
        #expect(!AgentPlatformPolicy.iOS.offers(AgentBackend.acp("claude-code")))
        #expect(setup.panel.offeredRemoteAgents(.iOS) == [.remote(setup.agentID)])
    }

    @Test func aRemoteAgentSetsUpTheSheetWithoutAnAPIKey() async throws {
        let setup = try await RemoteSetup.make(sandboxed: true)
        defer { setup.finish() }
        await setup.settings.refreshAllKeys()
        #expect(setup.panel.offeredProviders(.iOS).isEmpty)
        #expect(setup.panel.hasConfiguredAgent(.iOS))
    }

    @Test func anAgentThatIsSwitchedOffIsNotOfferedOnIOS() async throws {
        let setup = try await RemoteSetup.make(sandboxed: true)
        defer { setup.finish() }
        setup.settings.setAgent(AgentChoiceKey.remote(setup.agentID), enabled: false)
        #expect(setup.panel.offeredRemoteAgents(.iOS).isEmpty)
        #expect(!setup.panel.hasConfiguredAgent(.iOS))
    }

    @Test func thePolicyKeepsAChosenRemoteAgentSelected() async throws {
        let setup = try await RemoteSetup.make(sandboxed: true)
        defer { setup.finish() }
        // A key of another provider is stored, so the panel would otherwise be moved to it while it is empty.
        _ = await setup.settings.saveKey("test-key", for: .gemini)
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.conform(to: .iOS)
        #expect(setup.panel.backend == .remote(setup.agentID))
        #expect(setup.panel.availability == .ready)
    }

    @Test func aRunningRemoteConversationIsNeverMovedToAnotherProvider() async throws {
        let setup = try await RemoteSetup.make(sandboxed: true)
        defer { setup.finish() }
        _ = await setup.settings.saveKey("test-key", for: .gemini)
        setup.panel.selectBackend(.remote(setup.agentID))
        setup.panel.append(.assistant(text: "Said so far."))
        setup.panel.conform(to: .iOS)
        #expect(setup.panel.backend == .remote(setup.agentID))
        // The agent is removed meanwhile: the conversation stays with it (shown for reading) until the person chooses.
        await setup.settings.removeRemoteAgent(setup.agentID)
        setup.panel.conform(to: .iOS)
        #expect(setup.panel.backend == .remote(setup.agentID))
        #expect(setup.panel.entries.count == 1)
    }

    @Test func anEmptyPanelWhoseRemoteAgentIsGoneMovesToTheAPI() async throws {
        let setup = try await RemoteSetup.make(sandboxed: true)
        defer { setup.finish() }
        setup.panel.selectBackend(.remote(setup.agentID))
        await setup.settings.removeRemoteAgent(setup.agentID)
        setup.panel.conform(to: .iOS)
        #expect(setup.panel.backend == .api)
    }

    @Test func aProviderMenuChoiceLeavesTheRemoteAgentOnlyWhenThePersonChoosesIt() async throws {
        let setup = try await RemoteSetup.make(sandboxed: true)
        defer { setup.finish() }
        _ = await setup.settings.saveKey("test-key", for: .gemini)
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(setup.panel.providerMenuChoices(.iOS) == [.gemini])
        setup.panel.selectProvider(.gemini)
        #expect(setup.panel.backend == .api)
        #expect(setup.panel.provider == .gemini)
    }
}

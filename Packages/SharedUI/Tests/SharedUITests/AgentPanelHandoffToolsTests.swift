import AgentKit
import Foundation
import Testing

@testable import SharedUI
@testable import SyncKit

/// The agent that takes over a conversation is told what it has itself, not what the agent before it claimed (#1209).
/// Scripted agents and synthetic conversations only.
@MainActor
@Suite struct AgentPanelHandoffToolsTests {
    private let acp = AgentPanelACPTests()
    private let server = ACPMCPServer.stdio(name: "note62", command: "/bundle/note62-mcp-bridge")
    private let claim = "I have the Note62 tools."
    private let has = "You have the Note62 tools in this session."
    private let hasNone = "You have no Note62 tools in this session: you work only with the files of the vault."

    /// Puts an earlier conversation on screen and switches from the direct API to the local agent.
    private func handOverToLocal(mcp: [ACPMCPServer]) async throws -> String {
        let setup = try await acp.setup([[.text("Hi.")]], mcp: mcp)
        defer { acp.finish(setup) }
        setup.panel.selectBackend(.api)
        setup.panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        setup.panel.append(.assistant(text: claim))
        setup.panel.selectBackend(.acp("fake"))
        #expect(await acp.ask(setup, "Which tools do you have?"))
        return try #require(promptTexts(setup.agent).first)
    }

    private func expectDisowned(_ context: String) {
        #expect(context.contains("Earlier agent: " + claim))
        #expect(!context.contains("Assistant:"))
        #expect(context.contains(AgentPanelModel.earlierClaimsNote))
    }

    @Test func aLocalAgentWithTheToolsIsToldItHasThem() async throws {
        let context = try await handOverToLocal(mcp: [server])
        expectDisowned(context)
        #expect(context.contains(has))
        #expect(!context.contains("no Note62 tools"))
    }

    @Test func aLocalAgentWithoutTheServerIsToldItHasNone() async throws {
        let context = try await handOverToLocal(mcp: [])
        expectDisowned(context)
        #expect(context.contains(hasNone))
    }

    @Test func anAgentThatRefusesTheToolsIsToldItHasNone() async throws {
        // The scripted agent does not take SSE servers.
        let context = try await handOverToLocal(mcp: [.sse(name: "note62", url: "http://localhost/sse")])
        expectDisowned(context)
        #expect(context.contains(hasNone))
        #expect(!context.contains(has))
    }

    @Test func aServerAgentIsToldItWorksWithTheServersCopy() async throws {
        let servers = [server]
        let setup = try await RemoteSetup.make(mcpServers: { _ in servers })
        defer { setup.finish() }
        let agent = ScriptedACPAgent([[.text("Hi.")]])
        setup.connector.serve(agent)
        setup.panel.selectBackend(.api)
        setup.panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        setup.panel.append(.assistant(text: claim))
        setup.panel.selectBackend(.remote(setup.agentID))
        #expect(await setup.ask("Which tools do you have?"))
        let context = try #require(promptTexts(agent).first)
        expectDisowned(context)
        #expect(context.contains("you work only with the files of the server's copy of the vault."))
        #expect(!context.contains(has))
    }

    @Test func aLocalAgentAfterAServerAgentIsToldItHasTheTools() async throws {
        let setup = try await acp.setup([[.text("Hi.")]], mcp: [server])
        defer { acp.finish(setup) }
        let connector = PanelConnector()
        let sleeper = PanelSleeper()
        setup.settings.remoteEnvironment = RemoteLinkEnvironment(
            connector: connector, options: ACPRemoteOptions(), sleep: sleeper.sleeper())
        let id = try await setup.settings.addRemoteAgent(
            name: "Server Agent", address: panelRemoteAddress, agentID: "claude")
        await setup.settings.saveRemoteToken(panelRemoteToken, agent: id)
        let remote = ScriptedACPAgent([[.text("I have no Note62 tools.")]])
        connector.serve(remote)
        setup.panel.selectBackend(.remote(id))
        #expect(await acp.ask(setup, "Hello"))
        // A conversation without a switch carries nothing new.
        #expect(promptTexts(remote) == ["Hello"])
        #expect(setup.panel.hasNoteTools == false)
        setup.panel.selectBackend(.acp("fake"))
        #expect(await acp.ask(setup, "Which tools do you have?"))
        let context = try #require(promptTexts(setup.agent).first)
        #expect(context.contains("Earlier agent: I have no Note62 tools."))
        #expect(context.contains(has))
        #expect(!context.contains("You have no Note62 tools"))
    }

    @Test func nothingIsClaimedBeforeTheNewSessionHasStarted() async throws {
        let setup = try await acp.setup([], mcp: [server])
        defer { acp.finish(setup) }
        setup.panel.selectBackend(.api)
        setup.panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        setup.panel.append(.assistant(text: claim))
        setup.panel.selectBackend(.acp("fake"))
        #expect(setup.panel.hasNoteTools == nil)
        let context = try #require(setup.panel.handoffPrompt)
        expectDisowned(context)
        #expect(!context.contains("Note62 tools in this session"))
    }

    @Test func aSwitchBetweenLocalAgentsSaysWhatTheNewOneHas() async throws {
        let setup = try await acp.setup([[.text("Hi.")]], mcp: [server])
        defer { acp.finish(setup) }
        setup.settings.addACPAgent(preset: ACPAgentCommand(id: "other", name: "Other Agent", executable: "other-acp"))
        #expect(setup.panel.backend == .acp("fake"))
        setup.panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        setup.panel.append(.assistant(text: claim))
        setup.panel.selectBackend(.acp("other"))
        #expect(await acp.ask(setup, "Which tools do you have?"))
        let context = try #require(promptTexts(setup.agent).first)
        expectDisowned(context)
        #expect(context.contains(has))
    }

    @Test func theDirectAPIDisownsTheClaimsOnlyWhenSomethingIsHandedOver() async throws {
        let setup = try await acp.setup([])
        defer { acp.finish(setup) }
        setup.panel.selectBackend(.api)
        #expect(!setup.panel.apiSystemPrompt(vaultRules: nil).contains(AgentPanelModel.earlierClaimsNote))
        setup.panel.append(.user(text: "Hello", note: nil, selectionCharacters: nil))
        setup.panel.append(.assistant(text: claim))
        setup.panel.selectBackend(.acp("fake"))
        setup.panel.selectBackend(.api)
        #expect(setup.panel.apiSystemPrompt(vaultRules: nil).contains(AgentPanelModel.earlierClaimsNote))
    }
}

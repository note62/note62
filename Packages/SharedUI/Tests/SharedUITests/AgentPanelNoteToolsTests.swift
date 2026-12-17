import AgentKit
import Foundation
import Testing

@testable import SharedUI

/// The panel says whether the ACP agent of the conversation got the MCP server of Note62 (docs/08, #680). The agent
/// is a script: no process is started, no model is asked.
@MainActor
@Suite struct AgentPanelNoteToolsTests {
    private let acp = AgentPanelACPTests()

    @Test func theBadgeFollowsWhatTheSessionWasGiven() async throws {
        let server = ACPMCPServer.stdio(name: "note62", command: "/bundle/note62-mcp-bridge")
        let setup = try await acp.setup([[.text("Hi.")]], mcp: [server])
        defer { acp.finish(setup) }
        #expect(setup.panel.hasNoteTools == nil)
        #expect(await acp.ask(setup, "Hello"))
        #expect(setup.panel.hasNoteTools == true)
        // The entry reached the agent as a command, with its environment.
        #expect(setup.agent.mcpServers.first?["command"]?.stringValue == "/bundle/note62-mcp-bridge")
        setup.panel.endACPConversation()
        #expect(setup.panel.hasNoteTools == nil)
    }

    @Test func anAgentWithoutTheServerIsSaidToHaveNoTools() async throws {
        let setup = try await acp.setup([[.text("Hi.")]], mcp: [])
        defer { acp.finish(setup) }
        #expect(await acp.ask(setup, "Hello"))
        #expect(setup.panel.hasNoteTools == false)
    }
}

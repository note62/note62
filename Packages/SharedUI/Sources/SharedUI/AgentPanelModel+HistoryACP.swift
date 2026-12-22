import AgentKit
import Foundation

extension AgentPanelModel {
    /// The session the conversation had with this agent when the agent can take it up again (`session/load`); `nil`
    /// otherwise, and then a new session starts and gets the conversation as text.
    func resumedACPSession(
        client: ACPClient, capabilities: ACPAgentCapabilities
    ) async -> ACPSessionID? {
        // The agent was launched meanwhile: another window may have encrypted the conversation since the message was sent.
        adoptSealingByAnotherWindow(endingTurn: false)
        guard let earlier = conversation?.acpResume, capabilities.loadSession else { return nil }
        let loaded = await loadACPSession(earlier, client: client, capabilities: capabilities)
        return loaded ? earlier : nil
    }

    /// The MCP servers a session of this client really gets: none for a remote agent, which the client sends none
    /// to and note62d gives none either (docs/08, #1088), so the panel does not claim tools that never reached it.
    func sessionMCPServers(client: ACPClient, capabilities: ACPAgentCapabilities) -> [ACPMCPServer] {
        client.configuration.isRemote ? [] : acpMCPServers(capabilities)
    }

    /// `session/load` of a session the agent kept; `false` when it does not know it any more (then a new session starts and
    /// gets the conversation as text).
    private func loadACPSession(
        _ id: ACPSessionID, client: ACPClient, capabilities: ACPAgentCapabilities
    ) async -> Bool {
        let servers = sessionMCPServers(client: client, capabilities: capabilities)
        do {
            try await client.loadSession(id, mcpServers: servers)
            sessionMCP = (servers, capabilities)
            noteToolsRefused = false
            hasNoteTools = !servers.isEmpty
            mcpConfigurationChanged()
            return true
        } catch ACPError.unsupported {
            let loaded = (try? await client.loadSession(id, mcpServers: [])) != nil
            if loaded {
                sessionMCP = ([], capabilities)
                noteToolsRefused = true
                hasNoteTools = false
                mcpConfigurationChanged()
            }
            return loaded
        } catch {
            return false
        }
    }
}

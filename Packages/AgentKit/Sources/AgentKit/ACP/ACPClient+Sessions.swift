import Foundation

// `session/new` and `session/load` share what they send and what they take from the answer.

extension ACPClient {
    /// `session/load`: the agent takes up a session it kept (`ACPAgentCapabilities.loadSession`) and answers when it is
    /// loaded. Before that it replays the whole conversation as `session/update` notifications; the client drops them,
    /// because the panel shows the conversation from its own record. Throws `ACPError.unsupported` when the agent
    /// cannot load sessions, and the error of the agent when it does not know this one (the caller starts a new session).
    public func loadSession(_ id: ACPSessionID, mcpServers: [ACPMCPServer] = []) async throws {
        guard let initializeResult else { throw ACPError.notInitialized }
        guard initializeResult.capabilities.loadSession else { throw ACPError.unsupported("session/load") }
        guard sessions[id] == nil else { throw ACPError.malformed("The session is already open.") }
        var state = SessionState()
        state.replaying = true
        sessions[id] = state
        let result: JSONValue
        do {
            // The notifications of the replay are handled before this response (the connection dispatches the
            // messages in the order they came), so the flag is still set for all of them.
            var fields = try sessionParameters(mcpServers: mcpServers, capabilities: initializeResult.capabilities)
            fields["sessionId"] = .string(id)
            let params = JSONValue.object(fields)
            result = try await connection.request("session/load", params)
        } catch {
            sessions[id] = nil
            throw error
        }
        sessions[id]?.replaying = false
        sessions[id]?.configOptions = ACPConfigOption.list(response: result)
    }
}

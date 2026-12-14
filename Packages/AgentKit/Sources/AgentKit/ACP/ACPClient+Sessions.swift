import Foundation

// `session/new` and `session/load` share what they send and what they take from the answer.

extension ACPClient {
    /// The parameters of `session/new` and `session/load`: what `sessionParameters` decides may leave the device and,
    /// for Claude Code, the tools the agent must not have (`_meta.claudeCode.options.disallowedTools`).
    func sessionParams(
        mcpServers: [ACPMCPServer], disallowedTools: [String], capabilities: ACPAgentCapabilities
    ) throws -> JSONValue {
        var fields = try sessionParameters(mcpServers: mcpServers, capabilities: capabilities)
        if !disallowedTools.isEmpty {
            fields["_meta"] = [
                "claudeCode": ["options": ["disallowedTools": .array(disallowedTools.map { .string($0) })]]
            ]
        }
        return .object(fields)
    }

    /// Keeps the modes of the answer to `session/new` or `session/load`, with the mode the agent announced while it
    /// replayed a loaded session (that is the one it is in now).
    func adoptModes(of id: ACPSessionID, from result: JSONValue) {
        sessions[id]?.modes = ACPSessionModes(result["modes"])
        if let replayed = sessions[id]?.replayedMode { sessions[id]?.modes?.currentID = replayed }
        sessions[id]?.replayedMode = nil
    }

    /// `session/load`: the agent takes up a session it kept (`ACPAgentCapabilities.loadSession`) and answers when it is
    /// loaded. Before that it replays the whole conversation as `session/update` notifications; the client drops them,
    /// because the panel shows the conversation from its own record. Throws `ACPError.unsupported` when the agent
    /// cannot load sessions, and the error of the agent when it does not know this one (the caller starts a new session).
    public func loadSession(
        _ id: ACPSessionID, mcpServers: [ACPMCPServer] = [], disallowedTools: [String] = []
    ) async throws {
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
            var params = try sessionParams(
                mcpServers: mcpServers, disallowedTools: disallowedTools, capabilities: initializeResult.capabilities)
            if case .object(var fields) = params {
                fields["sessionId"] = .string(id)
                params = .object(fields)
            }
            result = try await connection.request("session/load", params)
        } catch {
            sessions[id] = nil
            throw error
        }
        sessions[id]?.replaying = false
        sessions[id]?.configOptions = ACPConfigOption.list(response: result)
        adoptModes(of: id, from: result)
    }
}

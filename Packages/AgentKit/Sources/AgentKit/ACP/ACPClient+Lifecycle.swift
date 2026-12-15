import Foundation
import VaultKit

// What the client does with the notifications of the agent and with the end of the connection.

extension ACPClient {
    func handle(notification method: String, params: JSONValue?) async {
        switch method {
        case "session/update":
            guard let sessionID = params?["sessionId"]?.stringValue, let update = params?["update"] else {
                eventSink.yield(.diagnostic("A session/update without a session or an update."))
                return
            }
            if sessions[sessionID]?.replaying == true {
                // Not shown, but the mode the agent is in after the replay is still the mode it announced last.
                let isModeUpdate = update["sessionUpdate"]?.stringValue == "current_mode_update"
                if isModeUpdate { sessions[sessionID]?.replayedMode = update["currentModeId"]?.stringValue }
                return
            }
            let parsed = classifyMessage(ACPSessionUpdate(update), update: update, sessionID: sessionID)
            if handleConfigOptionsUpdate(parsed, sessionID: sessionID) { return }
            eventSink.yield(.update(sessionID: sessionID, parsed))
            yieldLimits(of: parsed, update: update, params: params, sessionID: sessionID)
            if update["sessionUpdate"]?.stringValue == "current_mode_update" {
                if let mode = update["currentModeId"]?.stringValue { sessions[sessionID]?.modes?.currentID = mode }
            }
        default:
            // `$/…` notifications and extensions are optional for the receiver.
            if !method.hasPrefix("$/") { eventSink.yield(.diagnostic("Ignored notification \(method).")) }
        }
    }

    /// What the protocol says, not what the text says: a message chunk outside a turn is a note of the agent, and a
    /// chunk with another `messageId` than the one before it starts a new message. The text is never looked at.
    private func classifyMessage(
        _ parsed: ACPSessionUpdate, update: JSONValue, sessionID: ACPSessionID
    ) -> ACPSessionUpdate {
        guard case .agentMessageChunk(let content) = parsed else { return parsed }
        guard sessions[sessionID]?.inTurn == true else { return .agentNote(content) }
        if let id = update["messageId"]?.stringValue {
            let previous = sessions[sessionID]?.lastMessageID
            sessions[sessionID]?.lastMessageID = id
            if let previous, previous != id { eventSink.yield(.update(sessionID: sessionID, .agentMessageBreak)) }
        }
        return parsed
    }

    /// A window of a subscription may ride on any update (or on the notification); `usage_update` carries its own.
    private func yieldLimits(
        of parsed: ACPSessionUpdate, update: JSONValue, params: JSONValue?, sessionID: ACPSessionID
    ) {
        var windows = AgentLimitWindow.windows(inMeta: params?["_meta"])
        if case .usage = parsed {} else { windows += AgentLimitWindow.windows(inMeta: update["_meta"]) }
        if !windows.isEmpty {
            eventSink.yield(.quota(sessionID: sessionID, AgentQuotaUpdate(windows: windows)))
        }
    }

    func connectionEnded(_ reason: ACPError) async {
        await beforeConnectionEnded?()
        // A second caller waits until the first has announced the end.
        guard !closed else {
            await endTask?.value
            return
        }
        closed = true
        let sink = eventSink
        let task = Task {
            sink.yield(.disconnected(reason))
            sink.finish()
        }
        endTask = task
        await task.value
    }
}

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
            let parsed = ACPSessionUpdate(update)
            if handleConfigOptionsUpdate(parsed, sessionID: sessionID) { return }
            eventSink.yield(.update(sessionID: sessionID, parsed))
            yieldLimits(of: parsed, update: update, params: params, sessionID: sessionID)
            let isModeUpdate = update["sessionUpdate"]?.stringValue == "current_mode_update"
            if isModeUpdate, let mode = update["currentModeId"]?.stringValue {
                // Not awaited: the answer to `session/set_mode` arrives through the loop that delivers this notification.
                Task { await self.modeChanged(sessionID, to: mode) }
            }
        default:
            // `$/…` notifications and extensions are optional for the receiver.
            if !method.hasPrefix("$/") { eventSink.yield(.diagnostic("Ignored notification \(method).")) }
        }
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
        // A second caller waits until the first has rejected the proposals and announced the end.
        guard !closed else {
            await endTask?.value
            return
        }
        closed = true
        let waiting = sessions
        var rejected: [UUID] = []
        for (id, state) in waiting {
            for wait in state.permissions.values {
                wait.resolver.resolve(.cancelled)
                wait.task.cancel()
            }
            rejected.append(contentsOf: state.proposals)
            sessions[id]?.proposals = []
        }
        // The proposals are rejected before the end is announced, so whoever sees `.disconnected` sees them settled.
        let ids = rejected
        let task = Task { [proposals, eventSink] in
            for proposal in ids { try? await proposals.reject(id: proposal) }
            // What the agent changed before the end is told before the end.
            await self.settleChanges(maxWait: self.configuration.settleTimeout)
            eventSink.yield(.disconnected(reason))
            // A slower comparison still announces what the agent changed: the stream ends after it,
            // without holding up the callers that wait for the end (a stopped turn, shutdown).
            Task {
                await self.waitForSettling()
                eventSink.finish()
            }
        }
        endTask = task
        await task.value
    }
}

import Foundation

// What the client does about an agent that asks too much or does not answer (docs/08, "Zaseknutí agenta").

extension ACPClient {
    /// The grace period of a cancel is over and the agent has not answered the prompt. A turn that the agent ended
    /// on its own does not get here: it was not cancelled by the timer.
    func markUnresponsive(_ sessionID: ACPSessionID, prompt number: Int) {
        guard sessions[sessionID]?.promptActive == true, sessions[sessionID]?.promptNumber == number else { return }
        sessions[sessionID]?.unresponsive = true
    }

    /// Cancels the turn and ends it on the client after `cancelGrace` if the agent has not: an agent that ignores
    /// the cancel is marked unresponsive, and `prompt` cuts it off. Whatever cancelled the turn (the person, a flood).
    func cancelWithGrace(_ sessionID: ACPSessionID, prompt number: Int) async {
        await cancel(session: sessionID)
        await endAfterGrace(sessionID, prompt: number)
    }

    /// The second half of `cancelWithGrace`, for a turn that was cancelled already.
    func endAfterGrace(_ sessionID: ACPSessionID, prompt number: Int) async {
        try? await Task.sleep(for: configuration.cancelGrace)
        markUnresponsive(sessionID, prompt: number)
        guard sessions[sessionID]?.promptNumber == number else { return }
        sessions[sessionID]?.promptRequest?.cancel()
    }

    /// Counts the permission request and tells whether the agent asks too often. The first request over the limit
    /// cancels the turn and is reported once; the rest are answered as cancelled without bothering anybody.
    func isPermissionFlood(_ sessionID: ACPSessionID) async -> Bool {
        let now = ContinuousClock.now
        let window = configuration.permissionRequestWindow
        var recent = (sessions[sessionID]?.permissionRequests ?? []).filter { now - $0 < window }
        recent.append(now)
        sessions[sessionID]?.permissionRequests = recent
        guard recent.count > configuration.permissionRequestLimit else { return false }
        if sessions[sessionID]?.throttled != true {
            sessions[sessionID]?.throttled = true
            eventSink.yield(.requestsThrottled(sessionID: sessionID))
            // The same bounded path as Stop: an agent that goes on ignoring the cancel is cut off.
            let number = sessions[sessionID]?.promptNumber ?? 0
            await cancel(session: sessionID)
            Task { await self.endAfterGrace(sessionID, prompt: number) }
        }
        return true
    }
}

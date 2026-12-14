import Foundation

// What the client does about an agent that asks too much or does not answer (docs/08, "Zaseknutí agenta").

extension ACPClient {
    /// The grace period of a cancel is over and the agent has not answered the prompt. A turn that the agent ended
    /// on its own does not get here: it was not cancelled by the timer.
    func markUnresponsive(_ sessionID: ACPSessionID, prompt number: Int) {
        guard sessions[sessionID]?.promptActive == true, sessions[sessionID]?.promptNumber == number else { return }
        sessions[sessionID]?.unresponsive = true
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
            await cancel(session: sessionID)
        }
        return true
    }
}

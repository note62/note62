import Foundation

// What the client does about an agent that does not answer (docs/08, "Zaseknutí agenta").

extension ACPClient {
    /// The grace period of a cancel is over and the agent has not answered the prompt. A turn that the agent ended
    /// on its own does not get here: it was not cancelled by the timer.
    func markUnresponsive(_ sessionID: ACPSessionID, prompt number: Int) {
        guard sessions[sessionID]?.promptActive == true, sessions[sessionID]?.promptNumber == number else { return }
        sessions[sessionID]?.unresponsive = true
    }

    /// Cancels the turn and ends it on the client after `cancelGrace` if the agent has not: an agent that ignores
    /// the cancel is marked unresponsive, and `prompt` cuts it off.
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
}

// Switching or closing a vault or a window with typed text that cannot be written: the same check as before quitting
// (`notesAtRiskOnQuit()`), and the person decides (docs/09).

extension AppModel {
    /// Whether the open vault may be left: at once when no typed text would be lost, else when the person discards it
    /// (``confirmDiscard``). When they stay, the copies written for the question are removed.
    func mayLeave() async -> Bool {
        if let leaveDecision { return await leaveDecision.value }
        let names = notesAtRiskOnQuit()
        guard !names.isEmpty else { return true }
        let ask = confirmDiscard
        let decision = Task { await ask(names) }
        leaveDecision = decision
        let discard = await decision.value
        leaveDecision = nil
        if !discard { quitWasCancelled() }
        return discard
    }

    /// The same for a window that is being closed, which has to be answered at once (the Mac).
    public func mayCloseWindow(confirmDiscard: ([String]) -> Bool) -> Bool {
        let names = notesAtRiskOnQuit()
        guard !names.isEmpty else { return true }
        if confirmDiscard(names) { return true }
        quitWasCancelled()
        return false
    }
}

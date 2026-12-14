import Foundation

// What a window offers when a vault is opened again (docs/08, "Historie konverzací"): the conversation that was last
// held in it. The history is on the disk and `refreshHistory()` lists it, so this works across the closing of the vault
// and of the app. The iOS sheet draws it; the Mac panel may use it too.

extension AgentPanelModel {
    /// The conversation the empty panel offers to go on with: the newest one of the history that can be opened now.
    /// An encrypted conversation is offered only while the notes are unlocked (its title is not known otherwise, and
    /// the list does not hint at what a locked note held). `nil` while a conversation is on the screen.
    public var latestConversation: AgentHistoryItem? {
        guard entries.isEmpty, !isRunning, conversation == nil, viewed == nil else { return nil }
        let canOpenLocked = canOpenLockedConversations
        return historyItems.first { item in
            if case .locked = item.content { return canOpenLocked }
            return true
        }
    }

    /// Opens `latestConversation`; `.unavailable` when there is none.
    @discardableResult
    public func resumeLatestConversation() -> AgentHistoryOpenResult {
        guard let latest = latestConversation else { return .unavailable }
        return openConversation(latest.id)
    }

    /// Writes the conversation to the disk now, with what has streamed in so far. For the moments an app can be ended
    /// without a notice (it goes to the background, where the system may close it).
    public func persistHistory() {
        guard historyStore != nil, !isShutDown else { return }
        flushText()
        saveHistoryNow()
    }
}

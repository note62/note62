import Foundation

extension LockFlowModel {
    /// From now until the returned function runs, the session asks this dialog before it deletes a conversation of the
    /// agent that cannot be encrypted.
    func installHistoryLossPrompt() -> () -> Void {
        let session = session
        session.confirmHistoryLoss = { [weak self] count in await self?.askHistoryLoss(count) ?? .cancel }
        return { [weak self] in
            session.confirmHistoryLoss = nil
            self?.answerHistoryLoss(.cancel)
        }
    }

    /// Shows the question and waits for `answerHistoryLoss`.
    func askHistoryLoss(_ count: Int) async -> HistoryLossChoice {
        // A question that is still open (it should not be) is answered "cancel" first: it never stays unanswered.
        answerHistoryLoss(.cancel)
        return await withCheckedContinuation { continuation in
            historyLossAnswer = continuation
            historyLoss = count
        }
    }

    /// The person's answer to the question about the conversations (`historyLoss`); does nothing when nothing is asked.
    /// The dialog calls it with `.cancel` when it goes away.
    public func answerHistoryLoss(_ choice: HistoryLossChoice) {
        guard let continuation = historyLossAnswer else { return }
        historyLossAnswer = nil
        historyLoss = nil
        continuation.resume(returning: choice)
    }

    /// The text of the question.
    public var historyLossMessage: String {
        let count = historyLoss ?? 0
        return String(
            localized: """
                Saved conversations with the agent hold the text of these notes and cannot be encrypted (\(count)). \
                If you protect the notes, those conversations are deleted. If you do not, nothing is changed.
                """)
    }
}

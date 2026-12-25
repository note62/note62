import Foundation

/// A list of suggestions that is being computed off the main thread, so that typing does not wait for it.
struct PendingSuggestions: Equatable, Sendable {
    let context: LinkCompletionContext
    let job: @Sendable () -> [LinkSuggestion]

    static func == (lhs: PendingSuggestions, rhs: PendingSuggestions) -> Bool { lhs.context == rhs.context }

    /// The list; cancelling the waiting task cancels a job that has not started yet.
    func answer() async -> [LinkSuggestion] {
        let worker = Task.detached(priority: .userInitiated) { [job] in Task.isCancelled ? [] : job() }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}

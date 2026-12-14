import Foundation

/// Waiting for the vault an intent needs, without a clock in the logic: the caller says how often to look and how
/// to pause, so the tests decide what time does.
public enum NoteIntentWaiting {
    /// Looks with `poll` until it gives a value, at most `attempts` times, calling `pause` between the looks.
    /// - Returns: the value, or `nil` when every look came back empty.
    /// - Throws: `CancellationError` as soon as the task is cancelled (also from `pause`), so a cancelled intent
    ///   never goes on to write.
    @MainActor public static func firstValue<T>(
        attempts: Int, poll: () -> T?, pause: () async throws -> Void
    ) async throws -> T? {
        for attempt in 0..<max(attempts, 1) {
            try Task.checkCancellation()
            if let value = poll() {
                try Task.checkCancellation()
                return value
            }
            if attempt + 1 < attempts { try await pause() }
        }
        return nil
    }
}

extension VaultSession {
    /// Whether an intent may use the session: the tree is loaded and the session runs; with `needsIndex` also the
    /// search index has settled (ready, failed or not wanted), because titles and aliases come from it.
    public func isReadyForIntent(needsIndex: Bool) -> Bool {
        guard !isLoading, !isStopped else { return false }
        guard needsIndex else { return true }
        switch indexState {
        case .ready, .failed: return true
        case .building: return false
        // Not started yet (it starts right after the first scan) unless the session has no index at all.
        case .disabled: return indexLocation == .none
        }
    }
}

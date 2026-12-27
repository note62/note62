import Foundation
import VaultKit

extension VaultSession {
    /// The batches of changes the watcher reports (the application's own writes are in them too). The stream ends
    /// when the session stops. The agent panel finds what an agent changed in it.
    public func changes() -> AsyncStream<[VaultChange]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<[VaultChange]>.makeStream()
        changeObservers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.changeObservers[id] = nil }
        }
        return stream
    }

    func broadcast(_ batch: [VaultChange]) {
        for observer in changeObservers.values { observer.yield(batch) }
    }

    func finishChangeObservers() {
        for observer in changeObservers.values { observer.finish() }
        changeObservers = [:]
    }
}

extension VaultSession {
    /// Runs `handler` with the paths of the notes that are about to be protected with a password, before the first file is
    /// encrypted (docs/16: what saved elsewhere holds their text has to be protected first). Returns the function that
    /// removes the observer.
    public func observeProtection(_ handler: @escaping @MainActor ([String]) -> Void) -> () -> Void {
        let id = UUID()
        observers.protection[id] = handler
        return { [weak self] in self?.observers.protection[id] = nil }
    }

    /// Adds a step that runs before notes are locked with a password, with their paths, and may refuse the locking by
    /// throwing (what saved elsewhere holds their text must be protected before the first file is encrypted, and when it
    /// cannot be, the notes stay as they are). Returns the function that removes the step.
    func addProtectionStep(_ step: @escaping @MainActor ([String]) async throws -> Void) -> () -> Void {
        let id = UUID()
        observers.steps[id] = step
        return { [weak self] in self?.observers.steps[id] = nil }
    }

    /// Runs `handler` when notes or folders were moved or renamed in the app, with the old and the new paths. Returns
    /// the function that removes the observer.
    public func observeMoves(_ handler: @escaping @MainActor ([(from: String, to: String)]) -> Void) -> () -> Void {
        let id = UUID()
        observers.moves[id] = handler
        return { [weak self] in self?.observers.moves[id] = nil }
    }
}

/// Observers of the encryption of notes and of moves in the app (`observeProtection`, `observeMoves`).
final class ProtectionObservers {
    var protection: [UUID: @MainActor ([String]) -> Void] = [:]
    var moves: [UUID: @MainActor ([(from: String, to: String)]) -> Void] = [:]
    /// Views that hold the content of a file (``ShownProtectedAttachment``), told after the tree was taken in; the
    /// argument says whether the file at a path itself may have changed.
    var files: [UUID: @MainActor ((String) -> Bool) -> Void] = [:]
    /// The observer of `observeExcludedFolderSaves`.
    var folderSaves: NotificationTokens?
    /// Observers that may be told not to delete (`VaultSession.observeGuardedProtection`).
    var guarded: [UUID: @MainActor ([String], HistoryProtectionStep) -> Int] = [:]
    var confirmHistoryLoss: (@MainActor (Int) async -> HistoryLossChoice)?
    /// Steps that must succeed before notes are locked (`VaultSession.addProtectionStep`): a throw refuses the locking.
    var steps: [UUID: @MainActor ([String]) async throws -> Void] = [:]
}

import Foundation
import IndexKit

/// Opening the index again: after it could not be opened, and when its database file was replaced on the disk.
extension VaultSession {
    /// Opens the index again after it could not be opened (``IndexState/failed(_:)`` without an index), e.g. when
    /// the user fixed the folder. Returns false when there is nothing to retry.
    @discardableResult
    func retryIndexing() -> Bool {
        guard !isStopped, index == nil, case .failed = indexState else { return false }
        startIndexing()
        return true
    }

    /// When the database file of the index was deleted or created again under the open index (a rebuild by another
    /// instance, a tool), the index is closed and opened again, which also brings it up to date: its connections
    /// would read a file that is gone. Returns true when it started that (the caller has nothing to read now; the
    /// change of ``indexRevision`` when the new index is ready makes the views read again).
    @discardableResult
    func recoverIndexIfReplaced() -> Bool {
        guard !isStopped, indexLocation != .none, let old = index, old.isReplacedOnDisk else { return false }
        indexTask?.cancel()
        indexTask = nil
        indexFollowTask?.cancel()
        indexFollowTask = nil
        indexEvents?.finish()
        indexEvents = nil
        stopEnrichment()
        index = nil
        indexer = nil
        taskCountsFailure = nil
        Task.detached { try? old.close() }
        startIndexing()
        return true
    }
}

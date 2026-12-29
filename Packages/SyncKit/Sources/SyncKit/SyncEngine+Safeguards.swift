import Foundation

/// The safeguards that stop a run before it deletes most of what is synchronized.
extension SyncEngine {
    /// A complete listing that lacks most of the known files is more likely a broken server than a mass deletion.
    /// One without any file at all asks whatever their number: an unmounted disk or a wrong folder looks like that.
    func guardAgainstBrokenListing() throws {
        guard !options.allowMassRemoteDeletion else { return }
        // Only what this run synchronizes: not the files the filter now excludes, not the oversized ones.
        // The journal records are metadata that are pruned in bulk: they are not what the safeguard protects.
        let tracked = state.entries.keys.filter { isGuarded($0) }
        let known = tracked.count
        // An incremental listing says what is deleted; for a complete one everything it does not show is missing.
        // A file whose twin is on the server was locked (`X` with `X.n62lock`) or unlocked for good (`X.n62lock` with
        // `X`), not deleted: the lock journal checks it before anything is erased here, so a transition of a note
        // with many attachments is not a mass deletion in either direction.
        let missing = tracked.filter {
            remoteView.entries[$0] == nil && (remoteView.isComplete || remoteView.deleted.contains($0))
                && !isReplacedByLockTransition($0)
        }.count
        let listsNothing = remoteView.isComplete && remoteView.entries.isEmpty && missing > 0
        if listsNothing || (missing >= 10 && missing * 2 >= known) {
            throw SyncError.suspiciousRemoteDeletion(missing: missing, known: known)
        }
    }

    /// A local scan that lacks most of the known files is more likely an unmounted or emptied folder than a user
    /// who deleted them; the deletions would reach the server and every other device. A rename of many files
    /// (as many new local files as missing ones) is not counted.
    func guardAgainstEmptyLocalScan() throws {
        guard !options.allowMassLocalDeletion else { return }
        let tracked = state.entries.keys.filter { isGuarded($0) }
        let gone = tracked.filter { path in
            guard localInfos[path] == nil, notDownloaded[path] == nil, case .present = initialRemote(path) else {
                return false
            }
            return true
        }.count
        let created = Set(localInfos.keys).union(notDownloaded.keys)
            .filter { state.entries[$0] == nil && !SyncedMetadata.isConfiguration($0) }.count
        let missing = max(0, gone - created)
        if missing >= 10 && missing * 2 >= tracked.count {
            throw SyncError.suspiciousLocalDeletion(missing: missing, known: tracked.count)
        }
    }

    /// What the mass-deletion safeguards count: what this run synchronizes, and files that are not downloaded (they
    /// are present), never the lock records or the marks of journals.
    func isGuarded(_ path: String) -> Bool {
        inScope(path) && (!skippedPaths.contains(path) || notDownloaded[path] != nil)
            && !SyncedMetadata.isConfiguration(path)
    }
}

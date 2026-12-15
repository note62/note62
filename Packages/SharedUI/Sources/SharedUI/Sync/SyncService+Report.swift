import SyncKit

extension SyncService {
    /// Whether `report` replaces the one shown. A run that found nothing to do keeps the summary of the last one
    /// that did something, but never hides a warning: files that failed, a lock journal that could not be
    /// transferred and lock items that wait for a key must reach the user even when no file moved.
    nonisolated static func shouldShow(_ report: SyncReport, replacing previous: SyncReport?) -> Bool {
        !report.madeNoChanges || !report.failed.isEmpty || !report.lockJournalFailures.isEmpty
            || !report.lockDeferred.isEmpty || previous == nil
    }
}

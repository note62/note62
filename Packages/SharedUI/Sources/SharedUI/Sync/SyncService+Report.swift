import SyncKit

extension SyncService {
    /// Whether `report` replaces the one shown. A run that found nothing to do keeps the summary of the last one
    /// that did something, but never hides a warning: files that failed, a lock journal or the mark of a journal
    /// that could not be transferred and lock items that wait for a key must reach the user even when no file moved.
    nonisolated static func shouldShow(_ report: SyncReport, replacing previous: SyncReport?) -> Bool {
        !report.madeNoChanges || !report.failed.isEmpty || !report.lockJournalFailures.isEmpty
            || !report.lockDeferred.isEmpty || report.journalIssue != nil || previous == nil
    }
}

/// The settings of journals that a run could not transfer, for the summary of the last synchronization.
public struct JournalSyncIssue: Equatable, Sendable {
    public let count: Int
    /// The server does not accept them at all: it needs an update.
    public let needsServerUpdate: Bool
}

extension SyncReport {
    /// `nil` when nothing is wrong. What the first download holds back itself is no fault of the server.
    public var journalIssue: JournalSyncIssue? {
        let failures = journalFailures.filter { !DownloadOnlyAdapter.refused($0) }
        guard !failures.isEmpty else { return nil }
        return JournalSyncIssue(count: failures.count, needsServerUpdate: journalsRefused)
    }
}

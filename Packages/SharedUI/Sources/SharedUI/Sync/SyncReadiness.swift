import Foundation
import SyncKit

/// How a synchronization that was run to put the latest edits on the server ended.
public enum SyncReadiness: Equatable, Sendable {
    /// Nothing is left behind (or the vault is not synchronized at all).
    case ready
    /// The run failed as a whole (no connection, no access): what was edited may not be on the server.
    case failed
    /// No run that started after the request has ended, so nothing says what is on the server: the run waits for the
    /// window where the user settles conflicts, or the service is paused, locked, being set up again or stopped.
    case notRun
    /// The run went through but could not handle these files.
    case failedFiles(Set<String>)

    /// Whether a connection to a server that takes its copy of the vault now may be made, with `note` (the path of the
    /// note the agent is told about) in it.
    /// The files this result says are not on the server (`failed` says nothing about single files).
    var unsynchronized: Set<String> {
        if case .failedFiles(let paths) = self { paths } else { [] }
    }

    /// Whether every one of `paths` (what a message attaches) is on the server, judged by `left`, the files that
    /// the synchronization left off it.
    static func allows(_ paths: [String], left: Set<String>) -> Bool {
        !paths.contains { path in left.contains { VaultPathMatch.same($0, path) } }
    }

    func allows(note: String?) -> Bool {
        switch self {
        case .ready: return true
        case .failed, .notRun: return false
        case .failedFiles(let paths):
            guard let note else { return true }
            return !paths.contains { VaultPathMatch.same($0, note) }
        }
    }
}

private enum VaultPathMatch {
    static func same(_ a: String, _ b: String) -> Bool {
        a.precomposedStringWithCanonicalMapping == b.precomposedStringWithCanonicalMapping
    }
}

extension SyncReadiness {
    /// The paths that the runs of one synchronization left off the server, in the order the runs ended. A path that a
    /// run did put there (uploaded, downloaded or merged) is not among them from that run on.
    ///
    /// What is left off: files that failed, files in a group that differs only in letter case (they are left alone),
    /// files over the size limit, files that were still changing on the server (the next run decides), and files in
    /// conflict that were not put there. A conflict that the same report shows as uploaded is not left off: the engine
    /// kept the local version, uploaded it, and saved the server's version as a copy, so the server holds the note
    /// as it is here. Every other reason holds even if the same report lists the path as transferred (the report
    /// would contradict itself); a later report that transfers it clears it. Files that the synchronization ignores
    /// by the person's own rules are not on the server by choice, and files in locked or excluded folders are never
    /// attached to a message, so neither of them blocks a start.
    static func unsynchronized(in reports: [SyncReport]) -> Set<String> {
        var left = Set<String>()
        for report in reports {
            let transferred = Set(report.uploaded + report.downloaded + report.merged)
            left.subtract(transferred)
            left.formUnion(report.failed.map(\.path))
            left.formUnion(report.collisions.flatMap { $0 })
            left.formUnion(report.skipped)
            left.formUnion(report.deferred)
            left.formUnion(report.conflicts.map(\.path).filter { !transferred.contains($0) })
        }
        return left
    }
}

extension SyncService {
    /// Synchronizes (twice: a run that was going may have looked at the vault before the last edit) and says how it
    /// went. `syncNow()` returns normally also when the run failed, and also when it did not run at all (a deferral
    /// for the conflict window, a service that is stopped, being set up again or locked, a run that was cancelled);
    /// the result is in the state of the service and in the reports of the runs. Only a run that started after the
    /// request and ended proves what is on the server, so without one the result is `.notRun`, never `.ready`.
    /// A vault that is not synchronized (no account, or sync switched off) has nothing to wait for and is `.ready`.
    func synchronizeBeforeConnecting() async -> SyncReadiness {
        guard started, account.isEnabled else { return .ready }
        let earlier = reports.publishedCount
        // Every run that started after this point saw the vault as it is now; the one that is going now did not.
        let requested = runCount
        await syncNow()
        await syncNow()
        guard lastCompletedRun > requested else { return .notRun }
        if failure != nil { return .failed }
        var left = SyncReadiness.unsynchronized(in: reports.reports(after: earlier))
        left.formUnion(failedFiles.map(\.path))
        return left.isEmpty ? .ready : .failedFiles(left)
    }
}

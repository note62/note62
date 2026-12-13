import Foundation

/// How a synchronization that was run to put the latest edits on the server ended.
public enum SyncReadiness: Equatable, Sendable {
    /// Nothing is left behind (or the vault is not synchronized at all).
    case ready
    /// The run failed as a whole (no connection, no access): what was edited may not be on the server.
    case failed
    /// The run went through but could not handle these files.
    case failedFiles(Set<String>)

    /// Whether a connection to a server that takes its copy of the vault now may be made, with `note` (the path of the
    /// note the agent is told about) in it.
    func allows(note: String?) -> Bool {
        switch self {
        case .ready: return true
        case .failed: return false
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

extension SyncService {
    /// Synchronizes (twice: a run that was going may have looked at the vault before the last edit) and says how it
    /// went. `syncNow()` returns normally also when the run failed; the result is in the state of the service.
    func synchronizeBeforeConnecting() async -> SyncReadiness {
        guard started, account.isEnabled else { return .ready }
        await syncNow()
        await syncNow()
        if failure != nil { return .failed }
        return failedFiles.isEmpty ? .ready : .failedFiles(Set(failedFiles.map(\.path)))
    }
}

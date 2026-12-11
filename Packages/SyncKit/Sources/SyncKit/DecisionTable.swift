import Foundation

/// Local side of one path, as seen now.
public enum LocalState: Sendable, Equatable {
    case absent
    case present(hash: String)
}

/// Remote side of one path, as seen now.
public enum RemoteState: Sendable, Equatable {
    case absent
    /// `hash` is known only when the adapter reports it (see ``SyncCapabilities/contentHash``).
    case present(version: String, hash: String?)
}

/// What to do with one path (`docs/06-sync.md`, point 3 of the algorithm).
public enum SyncDecision: Sendable, Equatable {
    case nothing
    /// Upload the local file (conditional on the remote version, or `createOnly` when it does not exist).
    case upload
    case download
    /// Both sides have the same content, only the base is updated.
    case adoptBase
    /// Both sides changed and the remote hash is unknown: download and compare, then `adoptBase` or `conflict`.
    case compareContent
    case conflict
    case deleteRemote
    /// Remove the local file (into the vault trash).
    case deleteLocal
    /// Both sides are gone: drop the base entry.
    case forget
}

/// The decision table of `docs/06-sync.md` as a pure function. L = local, R = remote, B = base.
///
/// A change always wins over a deletion. Content is never overwritten blindly: when both sides changed and the
/// content differs, the result is `conflict`.
public func decideSync(base: SyncBaseEntry?, local: LocalState, remote: RemoteState) -> SyncDecision {
    guard let base else {
        switch (local, remote) {
        case (.absent, .absent): return .nothing
        case (.present, .absent): return .upload
        case (.absent, .present): return .download
        case (.present(let localHash), .present(_, let remoteHash)):
            return bothChanged(localHash: localHash, remoteHash: remoteHash)
        }
    }
    switch (local, remote) {
    case (.absent, .absent): return .forget
    case (.absent, .present(let version, let remoteHash)):
        return remoteIsUnchanged(base: base, version: version, hash: remoteHash) ? .deleteRemote : .download
    case (.present(let localHash), .absent):
        return localHash == base.hash ? .deleteLocal : .upload
    case (.present(let localHash), .present(let version, let remoteHash)):
        let localChanged = localHash != base.hash
        // A known remote hash decides, in both directions: a changed version with the recorded content is no
        // remote change, and the recorded version with another content is one (see `remoteIsUnchanged`).
        let remoteChanged = !remoteIsUnchanged(base: base, version: version, hash: remoteHash)
        switch (localChanged, remoteChanged) {
        case (false, false):
            // The content is the recorded one; a version that moved anyway is only refreshed in the base.
            return RemoteVersion.same(version, base.remoteVersion) ? .nothing : .adoptBase
        case (true, false): return .upload
        case (false, true): return remoteHash == localHash ? .adoptBase : .download
        case (true, true): return bothChanged(localHash: localHash, remoteHash: remoteHash)
        }
    }
}

/// Whether the remote file still has the recorded content. A known content hash decides (a server may change the
/// version without changing the content, for example after a copy or a touch); without it the version does.
private func remoteIsUnchanged(base: SyncBaseEntry, version: String, hash: String?) -> Bool {
    if let hash { return hash == base.hash }
    return RemoteVersion.same(version, base.remoteVersion)
}

private func bothChanged(localHash: String, remoteHash: String?) -> SyncDecision {
    guard let remoteHash else { return .compareContent }
    return remoteHash == localHash ? .adoptBase : .conflict
}

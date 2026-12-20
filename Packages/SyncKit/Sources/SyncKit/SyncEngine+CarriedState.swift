import Foundation

/// A store that was synchronized without encryption and now presents itself as an encrypted vault: the server was
/// switched to the encrypted transport of `note62d` (`docs/adr/0008-sifrovany-prenos-note62d.md`, point 7). The files
/// and their versions are the same, only the names and the content cross the wire sealed, so the recorded state
/// stays valid and a conversion neither downloads what did not change nor turns a change made meanwhile into a
/// conflict.
extension SyncEngine {
    /// Whether the state recorded for the remote `old` is also the state of `new`: `new` is `old` behind the
    /// encryption layer (``EncryptedSyncAdapter/identifier``). The other way round, and another vault in the same
    /// place, start from an empty state.
    static func carriesOver(from old: String, to new: String) -> Bool {
        new.hasPrefix(old + EncryptedSyncAdapter.identifierMarker)
    }

    /// The carried-over state is trusted only while the remote looks like the same store: a complete listing that
    /// still shows every file the state knows. Anything else (a deletion on the server, another store at the same
    /// address, a listing that says nothing about deletions) starts over from an empty state, as before, and the
    /// content of every file is compared.
    func discardCarriedStateUnlessRemoteMatches(_ listing: RemoteListing) {
        guard stateCarriedOver else { return }
        stateCarriedOver = false
        defer { state.remoteIdentifier = adapter.identifier }
        let known = state.entries.keys.filter { options.filter.isSyncable($0) && !skippedPaths.contains($0) }
        if listing.isComplete && known.allSatisfy({ remoteView.entries[$0] != nil }) { return }
        state = SyncState()
        state.remoteIdentifier = adapter.identifier
        report.stateWasReset = true
        carriedStateDiscarded = true
    }
}

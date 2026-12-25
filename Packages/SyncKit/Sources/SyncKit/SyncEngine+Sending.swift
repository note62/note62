import Foundation

/// An upload the server stored although its answer never arrived (`docs/06-sync.md`, "Ztracená odpověď nahrávání").
extension SyncEngine {
    /// Uploads of a run after which the state is no longer saved before each of them: the typing this protects makes
    /// small runs, and a run that sends thousands of files must not write the state thousands of times.
    static var savedSendings: Int { 20 }

    /// Remembers the content that is about to be sent. A run that stops with an error saves the state anyway; the
    /// state is saved before the upload of a known file too, for an app that ends while it waits for the answer.
    func noteSending(_ path: String, data: Data, hash: String) async throws {
        guard !LockStatePaths.isSynced(path) else { return }
        if Self.isMergeable(path) { try await storage.saveBaseContent(data, hash: hash) }
        state.sending[path] = hash
        if state.entries[path] != nil && report.uploaded.count < Self.savedSendings {
            try await storage.saveState(state)
        }
    }

    /// When the server holds what an earlier upload sent, that content is the last synchronized one: what was typed
    /// since is an ordinary edit of this device, not a conflict with its own older text.
    func settleSentContent(_ path: String, local: LocalState, remote: RemoteState) async throws {
        // The run may have removed the file itself (the choice to take what the server has).
        if local == .absent {
            state.sending[path] = nil
            return
        }
        guard let sent = state.sending[path], case .present(var version, var hash) = remote else { return }
        if let base = state.entries[path], RemoteVersion.same(version, base.remoteVersion) { return }
        var racy = remoteRacy[path] ?? false
        if hash == nil {
            let file: RemoteFile
            do { file = try await adapter.read(path) } catch SyncAdapterError.notFound { return }
            hash = ContentHash.sha256Hex(file.data)
            (version, racy) = (file.info.version, file.info.isRacy)
        }
        state.sending[path] = nil
        guard hash == sent else { return }
        state.entries[path] = SyncBaseEntry(
            hash: sent, size: -1, modified: Self.untrustedTime, remoteVersion: version, recordedAt: clock(),
            remoteRacy: racy)
    }
}

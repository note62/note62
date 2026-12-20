import Foundation
import VaultKit

extension SyncEngine {
    /// Replaces a remote version the synchronization cannot address with the local one: the object that the server
    /// stores under a name in another Unicode form (`issue`, ``ListingIssue/Kind/nameNotNFC``) is deleted from the
    /// server, so that the next run uploads the local file of the same name in NFC. The user asks for it explicitly.
    ///
    /// Only for a file that exists in the vault and that the next run uploads (in scope, not ignored, within the size limit): the object on the server may be the only copy of
    /// a note, and nothing is deleted unless the local file takes its place. Nothing else on the server is touched
    /// (a synchronized file that collides with the name keeps its version). The issue is forgotten and the next run
    /// lists the server in full.
    public func replaceRemoteName(_ issue: ListingIssue) async throws {
        guard !isRunning else { throw SyncError.alreadyRunning }
        guard issue.kind == .nameNotNFC else { throw SyncError.cannotReplaceRemoteName(issue.name) }
        let path = VaultPath.normalized(issue.name)
        // Only a file the next run will really upload: the rules of `scanLocal()` (scope, ignored, size limit).
        guard inScope(path), !local.isIgnored(path), let info = try await local.stat(path),
            info.size <= options.sizeLimit(for: path)
        else { throw SyncError.cannotReplaceRemoteName(issue.name) }
        isRunning = true
        defer { isRunning = false }
        try await loadState()
        try await adapter.removeUnaddressableName(issue)
        // A base without its counterpart on the server would make the next run read the missing counterpart as a
        // deletion and move the replacement to the trash: the local file starts again as a new one.
        if state.entries[path] != nil, try await adapter.stat(path) == nil { state.entries[path] = nil }
        state.listingIssues = state.listingIssues?.filter { !($0.kind == issue.kind && $0.name == issue.name) }
        // What the cursor left out is not known any more: the next run lists everything.
        state.remoteToken = nil
        state.remoteTokenScope = nil
        try await storage.saveState(state)
    }
}

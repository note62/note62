import Foundation
import VaultKit

extension SyncEngine {
    /// Replaces a remote version the synchronization cannot address with the local one: the object that the server
    /// stores under a name in another Unicode form (`issue`, ``ListingIssue/Kind/nameNotNFC``) is deleted from the
    /// server, so that the next run uploads the local file of the same name in NFC. The user asks for it explicitly.
    ///
    /// Only for a file that exists in the vault and is synchronized: the object on the server may be the only copy of
    /// a note, and nothing is deleted unless the local file takes its place. Nothing else on the server is touched
    /// (a synchronized file that collides with the name keeps its version). The issue is forgotten and the next run
    /// lists the server in full.
    public func replaceRemoteName(_ issue: ListingIssue) async throws {
        guard !isRunning else { throw SyncError.alreadyRunning }
        guard issue.kind == .nameNotNFC else { throw SyncError.cannotReplaceRemoteName(issue.name) }
        let path = VaultPath.normalized(issue.name)
        guard !local.isIgnored(path), try await local.stat(path) != nil else {
            throw SyncError.cannotReplaceRemoteName(issue.name)
        }
        isRunning = true
        defer { isRunning = false }
        try await loadState()
        try await adapter.removeUnaddressableName(issue)
        state.listingIssues = state.listingIssues?.filter { !($0.kind == issue.kind && $0.name == issue.name) }
        // What the cursor left out is not known any more: the next run lists everything.
        state.remoteToken = nil
        state.remoteTokenScope = nil
        try await storage.saveState(state)
    }
}

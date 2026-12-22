import Foundation
import LockKit
import VaultKit

/// What the first run of an account does when both this device and the server hold files (`docs/06-sync.md`,
/// "První synchronizace").
public enum FirstSyncMode: String, Sendable, Equatable, Codable {
    /// Upload and download both sides; files on both sides with different content are merged or kept as conflict
    /// copies. The behavior of an engine that nobody asks (a conversion, the server).
    case merge
    /// Stop before anything is transferred with ``SyncError/firstSyncNeedsDecision(localFiles:remoteFiles:)``.
    case ask
    /// The server wins: local files that the server does not hold with the same content go to the vault trash, then
    /// the server content is downloaded.
    case useServer
    /// This device wins: the server is overwritten with the local files and what only the server holds is deleted
    /// there, for every device. The deletions are checked by the mass-deletion safeguard
    /// (``SyncOptions/allowMassLocalDeletion``) like any other run.
    case useThisMac
}

extension SyncEngine {
    /// Sets what the first run does when both sides hold files. Only a run on an empty state looks at it.
    public func setFirstSyncMode(_ mode: FirstSyncMode) {
        firstSyncMode = mode
    }

    /// Decided once, after the listing and the removal of untouched starter files and before any transfer, on the
    /// first run of an account: no run has completed or applied a choice yet (``SyncState/awaitsFirstSync``) and
    /// nothing has been recorded. Nothing happens when one side is empty: then there is nothing to choose between.
    /// Lock state files are metadata and do not count. A vault converted to the
    /// encrypted transport whose carried-over state did not match is compared by content as before: the device
    /// synchronized it already, it joins nothing.
    func applyFirstSyncMode() async throws {
        guard state.awaitsFirstSync, state.entries.isEmpty, !stateCarriedOver, !carriedStateDiscarded,
            firstSyncMode != .merge
        else { return }
        // Files that are not downloaded are held by this device all the same: they are counted, and no choice
        // touches them or their copy on the server.
        let localFiles = Set(localInfos.keys).union(notDownloaded.keys).filter { isGuarded($0) }
        let remoteFiles = remoteView.entries.keys.filter { isGuarded($0) }
        guard !localFiles.isEmpty, !remoteFiles.isEmpty else { return }
        switch firstSyncMode {
        case .merge:
            return
        case .ask:
            throw SyncError.firstSyncNeedsDecision(localFiles: localFiles.count, remoteFiles: remoteFiles.count)
        case .useServer:
            try await trashLocalFilesTheServerReplaces(localFiles.filter { notDownloaded[$0] == nil }.sorted())
        case .useThisMac:
            try await adoptServerAsBase(remoteFiles)
        }
        // The choice is applied: a run that fails from here on continues it and never asks again.
        state.awaitsFirstSync = false
    }

    /// "Use the server": every local file that the server does not hold with the same content goes to the vault trash
    /// (recoverable), so the run downloads the server's version and uploads nothing of this device. A file whose
    /// remote content hash is equal stays; the run only records it.
    private func trashLocalFilesTheServerReplaces(_ paths: [String]) async throws {
        for path in paths {
            try Task.checkCancellation()
            if try await serverHoldsSameContent(path) { continue }
            // A snippet has no vault trash to go to (the hidden metadata folder): its content is kept in the history first.
            if SnippetPaths.isSnippet(path), let data = try? await local.read(localName(path)) {
                try await history.preserve(path: path, data: data, reason: .replacedByRemote)
            }
            try await local.trash(localName(path))
            localInfos[path] = nil
            localNames[path] = nil
            localHashes[path] = nil
            report.trashedForServer.append(path)
        }
    }

    /// Whether the server lists `path` with a content hash equal to the local file's.
    private func serverHoldsSameContent(_ path: String) async throws -> Bool {
        guard case .present(_, let remoteHash?) = initialRemote(path) else { return false }
        guard case .present(let localHash) = try await localState(path, fresh: false).state else { return false }
        return localHash == remoteHash
    }

    /// "Use this Mac": the server's files become the base, as if this device had synchronized them and changed
    /// everything since. The usual decisions then upload every local file over the server's version (conditionally,
    /// on the version just listed) and delete on the server what this device does not hold. A file that another
    /// device changes meanwhile fails the condition and is decided again: a change wins over the deletion.
    ///
    /// The deletions pass the thresholds of the local mass-deletion safeguard (``SyncOptions/allowMassLocalDeletion``,
    /// ``SyncError/suspiciousLocalDeletion(missing:known:)``), without its allowance for renames: a first run knows of
    /// no renames. When it stops the run, nothing has been recorded, so the next run asks again.
    private func adoptServerAsBase(_ remoteFiles: [String]) async throws {
        let deletions = remoteFiles.filter { localInfos[$0] == nil && notDownloaded[$0] == nil }.count
        if !options.allowMassLocalDeletion && deletions >= 10 && deletions * 2 >= remoteFiles.count {
            throw SyncError.suspiciousLocalDeletion(missing: deletions, known: remoteFiles.count)
        }
        let now = clock()
        // Everything is looked at first and recorded at once: a run that fails on the way records nothing of it.
        var seeds: [String: SyncBaseEntry] = [:]
        for path in remoteFiles where notDownloaded[path] == nil {
            guard let entry = remoteView.entries[path] else { continue }
            // A racy version without a hash cannot be trusted for a conditional write or deletion (another write may
            // carry it): the file is left to the usual decisions, which never lose it (download or conflict copy).
            if entry.isRacy && entry.contentHash == nil { continue }
            // The same content on both sides needs no base of its own: the usual adoption records it with its content
            // (the base of a later three-way merge).
            if try await serverHoldsSameContent(path) { continue }
            // An unknown remote hash is never equal to a local one: the local file is uploaded over it.
            seeds[path] = SyncBaseEntry(
                hash: entry.contentHash ?? "", size: entry.size, modified: Self.untrustedTime,
                remoteVersion: entry.version, recordedAt: now)
        }
        try await keepBaseContents(of: Set(seeds.values.map(\.hash)))
        state.entries.merge(seeds) { _, seed in seed }
    }

    /// A seeded base has no stored content. When a local note holds the same content (under another path: a move or a
    /// rename only in case, which take the base over), its verified copy becomes that content, the ancestor of a later
    /// three-way merge.
    private func keepBaseContents(of hashes: Set<String>) async throws {
        var missing = hashes.subtracting([""])
        for path in localInfos.keys.sorted() where !missing.isEmpty && Self.isMergeable(path) {
            try Task.checkCancellation()
            guard case .present(let hash) = try await localState(path, fresh: false).state, missing.contains(hash),
                let data = try? await local.read(localName(path)), ContentHash.sha256Hex(data) == hash
            else { continue }
            try await storage.saveBaseContent(data, hash: hash)
            missing.remove(hash)
        }
    }
}

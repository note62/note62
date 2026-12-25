import Foundation
import VaultKit

/// Folders are synchronized after the files (#982, `docs/06-sync.md`, "Složky"), so that an empty folder reaches the
/// other devices. Every folder is compared with the state the way a file is: here (L), on the server (R) and in the
/// last synchronized state (B). A folder goes away on one side only when it is in B, is gone from the other side and
/// is empty: content always wins, and a folder that is not empty is made again where it was deleted.
extension SyncEngine {
    /// Both sides know folders: the local store lists them and the adapter has ``SyncCapabilities/folders``.
    /// The folders of a listing, in NFC; none from an adapter without folders.
    func takeRemoteFolders(of listing: RemoteListing, into view: inout RemoteView) {
        guard adapter.capabilities.contains(.folders) else { return }
        view.folders = Set(listing.folders.map { VaultPath.normalized($0) })
        view.completeFolders = listing.completeFolders.map { VaultPath.normalized($0) }
    }

    /// Whether this listing says anything about a folder that the vault ignores: one on the server, one reported
    /// deleted, or a synchronized one the listing shows gone (also through a deleted or fully listed folder above
    /// it). It is left out like an ignored file: the change cursor must not pass it by, or the folder (or its
    /// deletion) would stay unknown after the rule is removed.
    func ignoresRemoteFolders() -> Bool {
        guard syncsFolders else { return false }
        for path in remoteView.folders where isIgnoredFolder(path) { return true }
        for path in remoteView.deleted where isIgnoredFolder(path) { return true }
        for path in state.folders ?? [] where isIgnoredFolder(path) && !initialRemoteFolder(path) { return true }
        return false
    }

    /// A folder the filter would synchronize but the vault ignores.
    private func isIgnoredFolder(_ path: String) -> Bool {
        options.filter.isSyncableFolder(path) && local.isIgnoredFolder(path)
    }

    var syncsFolders: Bool { localFolders != nil && adapter.capabilities.contains(.folders) }

    /// What this run synchronizes of folders: not `.note62/`, not what the filter or the vault ignores.
    func folderInScope(_ path: String) -> Bool {
        options.filter.isSyncableFolder(path) && !local.isIgnoredFolder(path)
    }

    /// The folders of the local scan that are synchronized, by NFC path (`localFolderNames` keeps other spellings).
    func takeLocalFolders(_ scanned: [String]?) {
        guard let scanned else {
            localFolders = nil
            return
        }
        var folders = Set<String>()
        for raw in scanned {
            let path = VaultPath.normalized(raw)
            guard folderInScope(path) else { continue }
            folders.insert(path)
            if !raw.unicodeScalars.elementsEqual(path.unicodeScalars) { localFolderNames[path] = raw }
        }
        localFolders = folders
    }

    /// Whether the folder was on the server as the listing says. An incremental listing names only what changed: a
    /// folder of the base is still there unless it or a folder above it was deleted, it lies in a folder that was
    /// listed in full without it, or it is a file now.
    func initialRemoteFolder(_ path: String) -> Bool {
        if remoteView.folders.contains(path) { return true }
        guard !remoteView.isComplete, state.folders?.contains(path) == true, remoteView.entries[path] == nil
        else { return false }
        var ancestor = path
        while !ancestor.isEmpty {
            if remoteView.deleted.contains(ancestor) { return false }
            ancestor = VaultPathHelper.parent(of: ancestor)
            if !ancestor.isEmpty && remoteView.entries[ancestor] != nil { return false }
        }
        return !remoteView.completeFolders.contains { $0 == path || path.hasPrefix($0 + "/") }
    }

    /// The folder safeguard: the same limits as for files, counted over the folders of the base alone, so that
    /// files and folders never trip each other's limit and the folders cannot slip past it either. A folder the
    /// server keeps after its deletion here (#1017) is not counted while it is still missing here: it was deleted
    /// here in an earlier run. Once it is back, it counts like any other folder.
    func guardAgainstMassFolderDeletion() throws {
        guard syncsFolders, let known = state.folders, let scanned = localFolders else { return }
        let kept = Set(state.keptRemoteFolders).subtracting(scanned)
        let tracked = known.filter { folderInScope($0) && !kept.contains($0) && !skippedPaths.contains($0) }
        if !options.allowMassRemoteDeletion {
            let missing = tracked.filter { !initialRemoteFolder($0) }.count
            if missing >= 10 && missing * 2 >= tracked.count {
                throw SyncError.suspiciousRemoteDeletion(missing: missing, known: tracked.count)
            }
        }
        if !options.allowMassLocalDeletion {
            let base = Set(tracked)
            let gone = tracked.filter { !scanned.contains($0) && initialRemoteFolder($0) }.count
            // A renamed folder is a new one here: as for files, it is not counted as gone.
            let created = scanned.filter { !base.contains($0) && !skippedPaths.contains($0) }.count
            let missing = max(0, gone - created)
            if missing >= 10 && missing * 2 >= tracked.count {
                throw SyncError.suspiciousLocalDeletion(missing: missing, known: tracked.count)
            }
        }
    }

    /// Compares every folder after the files are done, the deepest first, so that a folder is empty (or not) by
    /// the time its parent is decided.
    func processFolders() async throws {
        guard syncsFolders, let scanned = localFolders else { return }
        var base = Set(state.folders ?? [])
        var paths = scanned.union(base).union(remoteView.folders)
        paths = paths.filter { folderInScope($0) && !skippedPaths.contains($0) }
        let ordered = paths.sorted {
            let depths = ($0.split(separator: "/").count, $1.split(separator: "/").count)
            return depths.0 != depths.1 ? depths.0 > depths.1 : $0 < $1
        }
        var createdRemote = Set<String>()
        var kept = Set(state.keptRemoteFolders)
        defer { state.keptRemoteFolders = kept.sorted() }
        for path in ordered {
            try Task.checkCancellation()
            do {
                try await processFolder(
                    path, scanned: scanned, base: &base, createdRemote: &createdRemote, kept: &kept)
            } catch let error as SyncAdapterError {
                if error.abortsRun {
                    state.folders = base.sorted()
                    throw error
                }
                report.failed.append(.init(path: path, message: "\(error)"))
            } catch is CancellationError {
                state.folders = base.sorted()
                throw CancellationError()
            } catch {
                report.failed.append(.init(path: path, message: "\(error)"))
            }
        }
        state.folders = base.sorted()
    }

    private func processFolder(
        _ path: String, scanned: Set<String>, base: inout Set<String>, createdRemote: inout Set<String>,
        kept: inout Set<String>
    ) async throws {
        let remote = initialRemoteFolder(path) || createdRemote.contains(path)
        let known = base.contains(path)
        // Kept only while it is still gone here and still on the server, which the case below decides again.
        kept.remove(path)
        if scanned.contains(path) && remote {
            base.insert(path)
            return
        }
        // The files of this run may have made or removed the folder here (a download, a file in its place).
        let name = localFolderNames[path] ?? path
        let here = try await local.folderExists(name)
        switch (here, remote, known) {
        case (true, true, _):
            base.insert(path)
        case (true, false, false):
            if try await createRemoteFolder(path, createdRemote: &createdRemote) { base.insert(path) }
        case (false, true, false):
            // Left for the next run, which must see the folder again: the change token stays.
            if try await createLocalFolder(path) { base.insert(path) } else { report.deferred.append(path) }
        case (true, false, true):
            // Deleted on the server. Here it goes only when it is empty; what was put into it meanwhile wins and the
            // folder is made on the server again.
            if try await local.removeEmptyFolder(name) {
                report.foldersDeletedLocal.append(path)
                base.remove(path)
            } else if try await !createRemoteFolder(path, createdRemote: &createdRemote) {
                base.remove(path)
            }
        case (false, true, true):
            // Deleted here. The server deletes only an empty folder; one that got content meanwhile comes back here.
            // A server that cannot check and delete in one step keeps it (#1017): it stays known, so it is neither
            // made here again nor reported, and what another device puts into it later comes here with its files.
            do {
                if try await adapter.deleteFolder(path) {
                    report.foldersDeletedRemote.append(path)
                    base.remove(path)
                } else {
                    kept.insert(path)
                }
            } catch SyncAdapterError.preconditionFailed {
                if try await !createLocalFolder(path) {
                    base.remove(path)
                    report.deferred.append(path)
                }
            }
        case (false, false, _):
            base.remove(path)
        }
        try await countOperation()
    }

    /// Makes the folder here and tells whether it now exists in this very spelling. On a case-insensitive volume a
    /// folder spelled otherwise (`old` for `Old`, a rename on the server) stands in its place; it is not taken for
    /// this one, or its removal later in the run would be read as a deletion of `Old` too. The caller defers the folder
    /// (the change token stays), so the next run, after the old spelling went, makes the folder for real.
    private func createLocalFolder(_ path: String) async throws -> Bool {
        try await local.createFolder(path)
        guard try await local.folderExists(path) else { return false }
        report.foldersCreatedLocal.append(path)
        return true
    }

    /// Makes the folder on the server and tells whether it now exists there in this very spelling. A server that
    /// folds case answers for `old` when asked to make `Old` (a rename here); taking that for `Old` would make the
    /// deletion of `old` later in the run delete the same folder. The folder is deferred instead (the change token
    /// stays): `old` goes, and the next run makes `Old`.
    private func createRemoteFolder(_ path: String, createdRemote: inout Set<String>) async throws -> Bool {
        do {
            try await adapter.createFolder(path)
        } catch SyncAdapterError.preconditionFailed {
            report.deferred.append(path)
            return false
        }
        report.foldersCreatedRemote.append(path)
        var folder = path
        while !folder.isEmpty {
            createdRemote.insert(folder)
            folder = VaultPathHelper.parent(of: folder)
        }
        return true
    }
}

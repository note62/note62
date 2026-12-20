import Foundation

/// Move detection by content hash (`docs/06-sync.md`, point 5): a file that disappears and another that appears
/// with the same content in one run is a move, applied on the other side without transferring the content.
extension SyncEngine {
    private static let emptyHash = ContentHash.sha256Hex(Data())

    /// Local moves: the old path is gone locally and unchanged remotely, the new path is new locally and absent
    /// remotely, the hashes are equal. Done as an adapter `move`; when that fails the paths go through the normal
    /// decision (delete + create), nothing is lost either way.
    func detectLocalMoves() async throws {
        var removed: [String: [String]] = [:]  // base hash -> old paths
        for path in order where localInfos[path] == nil {
            guard let base = state.entries[path], base.hash != Self.emptyHash,
                case .present(let version, _) = initialRemote(path), RemoteVersion.same(version, base.remoteVersion)
            else { continue }
            if base.remoteRacy {
                // The version may hide a rewrite (same size, same time tick): only a moved file whose content is
                // verified, and old enough to be settled, is moved on the server.
                guard let checked = try await verifyRacyRemote(path, remote: initialRemote(path)), !checked.stillRacy,
                    case .present(_, let remoteHash?) = checked.remote, remoteHash == base.hash
                else { continue }
            }
            removed[base.hash, default: []].append(path)
        }
        guard !removed.isEmpty else { return }
        for path in order where localInfos[path] != nil && state.entries[path] == nil {
            guard case .absent = initialRemote(path),
                case .present(let hash) = try await localState(path, fresh: false).state,
                var candidates = removed[hash], !candidates.isEmpty
            else { continue }
            let source = candidates.removeFirst()
            removed[hash] = candidates
            guard let base = state.entries[source], let info = localInfos[path] else { continue }
            let moved: RemoteFileInfo
            do {
                moved = try await adapter.move(from: source, to: path)
            } catch let error as SyncAdapterError where !error.abortsRun {
                continue
            }
            // A server that changes the version on `MOVE` (or a file changed meanwhile) is not trusted: the old
            // version stays in the entry, the next run sees a remote change and compares content.
            let version = RemoteVersion.same(moved.version, base.remoteVersion) ? moved.version : base.remoteVersion
            // A base seeded from the server's listing ("Use this Mac", #977) has no stored content: the verified local
            // copy becomes it, the ancestor of a later three-way merge.
            if base.modified == Self.untrustedTime, Self.isMergeable(path) {
                let data = try? await local.read(localName(path))
                if let data, ContentHash.sha256Hex(data) == hash { try await storage.saveBaseContent(data, hash: hash) }
            }
            state.entries[source] = nil
            state.entries[path] = SyncBaseEntry(
                hash: hash, size: info.size, modified: info.modified, remoteVersion: version, recordedAt: clock(),
                remoteRacy: moved.isRacy)
            try await countOperation()
            handled.insert(source)
            handled.insert(path)
            report.moved.append(.init(from: source, to: path, wasUploaded: true))
        }
    }

    /// Remote moves: the old path is deleted remotely and unchanged locally, the new path is new remotely with the
    /// same known content hash (see ``SyncCapabilities/contentHash``) and absent locally. Done as a local move.
    func detectRemoteMoves() async throws {
        var vanished: [String: [String]] = [:]
        for path in order where handled.contains(path) == false {
            guard let base = state.entries[path], base.hash != Self.emptyHash, case .absent = initialRemote(path),
                case .present(let hash) = try await localState(path, fresh: false).state, hash == base.hash
            else { continue }
            vanished[hash, default: []].append(path)
        }
        guard !vanished.isEmpty else { return }
        for path in order where state.entries[path] == nil && !handled.contains(path) && localInfos[path] == nil {
            guard case .present(let version, let hash?) = initialRemote(path), var candidates = vanished[hash],
                !candidates.isEmpty
            else { continue }
            let source = candidates.removeFirst()
            vanished[hash] = candidates
            do {
                try await local.move(from: localName(source), to: path)
                await history.moved(from: source, to: path)
            } catch {
                continue  // not possible here: the normal decision downloads the file
            }
            guard let info = try await local.stat(path) else { continue }
            // The file was hashed before the move: a user edit in between would leave different content under
            // the remote hash. Verify what was really moved; when it differs, the entry cannot be trusted by size
            // and time, and the path goes through the normal decision (the edited file is then uploaded).
            let moved = try? await local.read(path)
            let verified = moved.map { ContentHash.sha256Hex($0) == hash } ?? false
            state.entries[source] = nil
            state.entries[path] = SyncBaseEntry(
                hash: hash, size: verified ? info.size : -1, modified: verified ? info.modified : -1,
                remoteVersion: version, recordedAt: clock(), remoteRacy: remoteRacy[path] ?? false)
            localInfos[source] = nil
            localNames[source] = nil
            localInfos[path] = info
            localHashes[source] = nil
            localHashes[path] = verified ? hash : nil
            try await countOperation()
            handled.insert(source)
            guard verified else { continue }
            handled.insert(path)
            report.moved.append(.init(from: source, to: path))
        }
    }
}

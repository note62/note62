import Foundation
import VaultKit

/// Names that differ only in letter case (`a.md`, `A.md`). A case-insensitive volume (default APFS, HFS+) keeps
/// them as one file, so a decision about one of them is a decision about the other: a "download" of `A.md` would
/// find `a.md`, and the missing `a.md` on the server would then delete the very file that was just recorded.
///
/// The engine therefore looks at such groups before it decides anything:
/// - a rename that only changes the case (`a.md` to `A.md`, on either side, with unchanged content) is applied as
///   a rename on the other side;
/// - a rename that both sides have made already and the state has not recorded (the answer of the server was lost, or
///   the app ended before the state was saved) moves the record to the new name;
/// - every other group is left alone (neither downloaded, uploaded nor deleted) and reported in
///   ``SyncReport/collisions``, so nothing is overwritten or lost until the user renames one of the files.
extension SyncEngine {
    func resolveCaseGroups() async throws {
        var groups: [String: Set<String>] = [:]
        func add(_ path: String) { groups[VaultPath.folded(path), default: []].insert(path) }
        localInfos.keys.forEach(add)
        // What the vault ignores is not synchronized, so a collision in it is nobody's problem.
        remoteView.entries.keys.filter { !local.isIgnored($0) }.forEach(add)
        for path in state.entries.keys where inScope(path) && !skippedPaths.contains(path) {
            add(path)
        }
        for names in groups.values where names.count > 1 {
            let sorted = names.sorted()
            if try await applyCaseRename(sorted) { continue }
            skippedPaths.formUnion(sorted)
            remoteScopeNarrowed = true
            report.collisions.append(sorted)
        }
        report.collisions.sort { $0.lexicographicallyPrecedes($1) }
    }

    /// `true` when the group is a pure rename of the recorded file that could be applied on the other side.
    private func applyCaseRename(_ names: [String]) async throws -> Bool {
        guard names.count == 2 else { return false }
        for (old, new) in [(names[0], names[1]), (names[1], names[0])] where isOnlyRecorded(old) {
            try await forgetRenamed(old, to: new)
            return true
        }
        for (old, new) in [(names[0], names[1]), (names[1], names[0])] {
            guard let base = state.entries[old], state.entries[new] == nil, !base.remoteRacy else { continue }
            let oldLocal = localInfos[old] != nil
            let newLocal = localInfos[new] != nil
            switch (initialRemote(old), initialRemote(new)) {
            case (.absent, .present(let version, let hash)) where oldLocal && !newLocal:
                guard Self.unchanged(base, version: version, hash: hash),
                    case .present(let localHash) = try await localState(old, fresh: false).state,
                    localHash == base.hash
                else { continue }
                do { try await local.move(from: localName(old), to: new) } catch { return false }
                await history.moved(from: old, to: new)
                try await alignFolderCase(of: new)
                guard let info = try await local.stat(new) else { return false }
                // The file was hashed before the move: verify what was really moved (as `detectRemoteMoves` does),
                // or an edit in between would be recorded under the old hash and never uploaded.
                let verified = (try? await local.read(new)).map { ContentHash.sha256Hex($0) == base.hash } ?? false
                localInfos[old] = nil
                localNames[old] = nil
                localInfos[new] = info
                localHashes[old] = nil
                localHashes[new] = verified ? base.hash : nil
                try await finishRename(
                    from: old, to: new, base: base, info: info, version: version, racy: false, verified: verified)
                return true
            case (.present(let version, let hash), .absent) where newLocal && !oldLocal:
                guard Self.unchanged(base, version: version, hash: hash),
                    case .present(let localHash) = try await localState(new, fresh: false).state,
                    localHash == base.hash, let info = localInfos[new]
                else { continue }
                let moved: RemoteFileInfo
                do {
                    moved = try await adapter.move(from: old, to: new)
                } catch let error as SyncAdapterError where !error.abortsRun {
                    return false  // for example a server that keeps both spellings as one file
                }
                // A server that changes the version on `MOVE` is not trusted: the old version stays in the entry.
                let kept = RemoteVersion.same(moved.version, base.remoteVersion) ? moved.version : base.remoteVersion
                try await finishRename(
                    from: old, to: new, base: base, info: info, version: kept, racy: moved.isRacy, verified: true)
                return true
            default:
                continue
            }
        }
        return false
    }

    /// A name the state knows and neither side has any more.
    private func isOnlyRecorded(_ path: String) -> Bool {
        state.entries[path] != nil && localInfos[path] == nil && notDownloaded[path] == nil
            && initialRemote(path) == .absent
    }

    /// The record of `old`, a name that is gone, is in the way of `new`. When both sides have `new`, the record is
    /// its last synchronized state (an edit made since on one side goes to the other); otherwise it is dropped, so
    /// that `new` is taken for a new file and nothing is deleted.
    private func forgetRenamed(_ old: String, to new: String) async throws {
        let onBothSides = localInfos[new] != nil && initialRemote(new) != .absent
        if onBothSides, var base = state.entries[old], state.entries[new] == nil {
            // The file is hashed, whatever its size and time.
            base.size = -1
            base.modified = Self.untrustedTime
            state.entries[new] = base
            await history.moved(from: old, to: new)
        }
        state.entries[old] = nil
        try await countOperation()
    }

    /// A case-insensitive volume moves the file into the folder that already exists under another spelling
    /// (`Notes/a.md` to `notes/a.md` leaves the folder `Notes`), so the disk would not match the name that is
    /// recorded. The folders themselves are then renamed too (a rename of the same folder, only its case changes);
    /// on a case-sensitive volume the move created the folder and the spellings agree already.
    private func alignFolderCase(of wanted: String) async throws {
        let wantedParts = wanted.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard wantedParts.count > 1 else { return }
        let folded = VaultPath.folded(wanted)
        guard let actual = try await local.scan().map(\.path).first(where: { VaultPath.folded($0) == folded }) else {
            return
        }
        var parts = actual.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == wantedParts.count else { return }
        for index in 0..<(parts.count - 1)
        where !parts[index].unicodeScalars.elementsEqual(wantedParts[index].unicodeScalars) {
            let source = parts[0...index].joined(separator: "/")
            let destination = (Array(wantedParts[0..<index]) + [wantedParts[index]]).joined(separator: "/")
            do { try await local.move(from: source, to: destination) } catch { return }
            await history.moved(from: source, to: destination)
            parts[index] = wantedParts[index]
        }
    }

    // swiftlint:disable:next function_parameter_count
    private func finishRename(
        from old: String, to new: String, base: SyncBaseEntry, info: LocalFileInfo, version: String, racy: Bool,
        verified: Bool
    ) async throws {
        state.entries[old] = nil
        // Content that is not the recorded one makes the size and time of the entry unmatchable: the file is
        // hashed again and goes through the normal decision (an edited file is uploaded).
        state.entries[new] = SyncBaseEntry(
            hash: base.hash, size: verified ? info.size : -1, modified: verified ? info.modified : -1,
            remoteVersion: version, recordedAt: clock(), remoteRacy: racy)
        try await countOperation()
        handled.insert(old)
        guard verified else { return }
        handled.insert(new)
        report.moved.append(.init(from: old, to: new))
    }

    private static func unchanged(_ base: SyncBaseEntry, version: String, hash: String?) -> Bool {
        if let hash { return hash == base.hash }
        return RemoteVersion.same(version, base.remoteVersion)
    }
}

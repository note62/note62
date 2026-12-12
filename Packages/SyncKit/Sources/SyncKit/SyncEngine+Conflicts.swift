import Foundation

/// What the user decided for a conflict.
public enum ConflictResolution: Sendable, Equatable {
    /// "Ponechat moje": the local file stays, the copy with the remote version goes to the trash.
    case keepMine
    /// "Ponechat vzdálené": the remote version replaces the local file, the copy goes to the trash.
    case keepRemote
    /// "Ponechat obě": both files stay as ordinary notes.
    case keepBoth
    /// A result made by hand (for example in a side-by-side comparison) replaces the local file, the copy goes to
    /// the trash.
    case custom(Data)
}

/// The data of the conflict window: the three versions side by side.
public struct ConflictDetail: Sendable, Equatable {
    public var conflict: SyncConflict
    /// The last synchronized version, when there was one and it is a text (the base content is stored for `.md`).
    public var base: Data?
    /// The local version at the time of the conflict.
    public var local: Data
    /// The remote version at the time of the conflict.
    public var remote: Data
    /// What is at `conflict.path` now (the user may have kept editing), `nil` when the file is gone.
    public var currentLocal: Data?
    /// What is at `conflict.copyPath` now, `nil` when the copy is gone.
    public var currentCopy: Data?
}

/// How big the stored versions of a conflict are (read without loading them).
public struct ConflictVersionSizes: Sendable, Equatable {
    public var base: Int?
    public var local: Int?
    public var remote: Int?
}

public enum ConflictError: Error, Equatable, Sendable {
    case notFound(String)
    case notOpen(String)
    case notResolved(String)
    /// The file changed after the conflict was resolved (undo) or while it was being resolved; nothing was changed.
    case changedMeanwhile(String)
    /// The content of a version is no longer stored.
    case contentMissing(String)
    /// A conflict of a locked note cannot be resolved with a text the window made (it would be readable).
    case notForLockedNote(String)
    /// A synchronization or another conflict action is running.
    case busy
}

/// The conflict list, kept in the sync state, and the actions on it. The files are changed through the local store
/// (the vault) and everything that is replaced or removed is saved in the history first, so no action loses data.
extension SyncEngine {
    /// How long a resolved conflict stays in the list and keeps its contents, so that it can be undone.
    static var resolvedConflictRetention: Double { 30 * 86400 }

    /// Open conflicts, oldest first (and the recently resolved ones when asked).
    public func conflicts(includeResolved: Bool = false) async throws -> [SyncConflict] {
        try await withConflictState { state.conflicts.filter { includeResolved || $0.isOpen } }
    }

    public func detail(of id: String) async throws -> ConflictDetail {
        try await withConflictState {
            let conflict = try conflict(id)
            return ConflictDetail(
                conflict: conflict,
                base: try await storage.baseContent(hash: conflict.baseHash ?? ""),
                local: try await content(conflict.localHash),
                remote: try await content(conflict.remoteHash),
                currentLocal: try await current(conflict.path),
                currentCopy: try await current(conflict.copyPath))
        }
    }

    /// The sizes of the stored versions, so that a window can skip `detail(of:)` for a huge file.
    public func versionSizes(of id: String) async throws -> ConflictVersionSizes {
        try await withConflictState {
            let conflict = try conflict(id)
            return ConflictVersionSizes(
                base: try await storage.baseContentSize(hash: conflict.baseHash ?? ""),
                local: try await storage.baseContentSize(hash: conflict.localHash),
                remote: try await storage.baseContentSize(hash: conflict.remoteHash))
        }
    }

    /// Resolves an open conflict. The next synchronization sends the result to the other devices.
    public func resolve(_ id: String, with resolution: ConflictResolution) async throws {
        try await withConflictState {
            let conflict = try conflict(id)
            guard conflict.isOpen else { throw ConflictError.notOpen(id) }
            if conflict.isLockConflict == true {
                try await resolveLockConflict(conflict, with: resolution)
                return
            }
            let kind: ConflictResolutionKind
            var result = try await current(conflict.path).map(ContentHash.sha256Hex)
            switch resolution {
            case .keepBoth:
                kind = .keepBoth
            case .keepMine:
                kind = .keepMine
                try await trashCopy(conflict)
            case .keepRemote:
                kind = .keepRemote
                let data = try await content(conflict.remoteHash)
                try await replace(conflict.path, with: data)
                try await trashCopy(conflict)
                result = conflict.remoteHash
            case .custom(let data):
                kind = .custom
                result = ContentHash.sha256Hex(data)
                try await storage.saveBaseContent(data, hash: result ?? "")
                try await replace(conflict.path, with: data)
                try await trashCopy(conflict)
            }
            update(id) {
                $0.resolution = kind
                $0.resolvedAt = clock()
                $0.resultHash = result
            }
        }
    }

    /// Takes a resolution back: the local version and the copy are as they were when the conflict arose. Only
    /// possible while the file still has what the resolution made of it.
    public func undoResolution(of id: String) async throws {
        try await withConflictState {
            let conflict = try conflict(id)
            guard let kind = conflict.resolution else { throw ConflictError.notResolved(id) }
            if conflict.isLockConflict == true {
                // Only the encrypted copy of the edit may have gone to the trash: it comes back, the locked note was
                // never touched.
                if try await current(conflict.path) == nil {
                    _ = try await local.write(
                        try await content(conflict.localHash), to: conflict.path, expectedHash: nil)
                }
                update(id) {
                    $0.resolution = nil
                    $0.resolvedAt = nil
                    $0.resultHash = nil
                }
                return
            }
            if kind != .keepBoth {
                let now = try await current(conflict.path)
                guard now.map(ContentHash.sha256Hex) == conflict.resultHash else {
                    throw ConflictError.changedMeanwhile(conflict.path)
                }
                if now.map(ContentHash.sha256Hex) != conflict.localHash {
                    try await replace(conflict.path, with: try await content(conflict.localHash))
                }
                if try await current(conflict.copyPath) == nil {
                    _ = try await local.write(
                        try await content(conflict.remoteHash), to: conflict.copyPath, expectedHash: nil)
                }
            }
            update(id) {
                $0.resolution = nil
                $0.resolvedAt = nil
                $0.resultHash = nil
            }
        }
    }

    /// The resolutions of a conflict of a locked note never touch the locked note of the other device and never
    /// write a readable file: "keep mine" and "keep both" leave the encrypted copy of the edit as a note of its own,
    /// "keep remote" moves that copy to the trash (and the history, encrypted), so the locked note is what remains.
    private func resolveLockConflict(_ conflict: SyncConflict, with resolution: ConflictResolution) async throws {
        let kind: ConflictResolutionKind
        switch resolution {
        case .keepBoth:
            kind = .keepBoth
        case .keepMine:
            kind = .keepMine
        case .keepRemote:
            kind = .keepRemote
            if let copy = try await current(conflict.path) {
                try await history.preserve(path: conflict.path, data: copy, reason: .beforeConflictResolution)
                guard try await current(conflict.path).map(ContentHash.sha256Hex) == ContentHash.sha256Hex(copy) else {
                    throw ConflictError.changedMeanwhile(conflict.path)
                }
                try await local.trash(conflict.path)
            }
        case .custom:
            throw ConflictError.notForLockedNote(conflict.path)
        }
        let result = try await current(conflict.path).map(ContentHash.sha256Hex)
        update(conflict.id) {
            $0.resolution = kind
            $0.resolvedAt = clock()
            $0.resultHash = result
        }
    }

    // MARK: Internals

    /// Runs `body` with the saved state loaded (the engine holds the state only while it synchronizes) and saves it
    /// afterwards. Refuses to run next to a synchronization.
    private func withConflictState<T: Sendable>(_ body: () async throws -> T) async throws -> T {
        guard !isRunning else { throw ConflictError.busy }
        isRunning = true
        defer { isRunning = false }
        report = SyncReport()
        try await loadState()
        let result = try await body()
        try await storage.saveState(state)
        return result
    }

    private func conflict(_ id: String) throws -> SyncConflict {
        guard let found = state.conflicts.first(where: { $0.id == id }) else { throw ConflictError.notFound(id) }
        return found
    }

    private func update(_ id: String, _ change: (inout SyncConflict) -> Void) {
        guard let index = state.conflicts.firstIndex(where: { $0.id == id }) else { return }
        change(&state.conflicts[index])
    }

    private func content(_ hash: String) async throws -> Data {
        guard let data = try await storage.baseContent(hash: hash) else { throw ConflictError.contentMissing(hash) }
        return data
    }

    private func current(_ path: String) async throws -> Data? {
        guard try await local.stat(path) != nil else { return nil }
        return try? await local.read(path)
    }

    /// Replaces the file (or creates it), after the old content went to the history. A change in between is an
    /// error, not an overwrite.
    private func replace(_ path: String, with data: Data) async throws {
        let existing = try await current(path)
        if let existing {
            try await history.preserve(path: path, data: existing, reason: .beforeConflictResolution)
        }
        guard try await local.write(data, to: path, expectedHash: existing.map(ContentHash.sha256Hex)) else {
            throw ConflictError.changedMeanwhile(path)
        }
    }

    private func trashCopy(_ conflict: SyncConflict) async throws {
        guard let copy = try await current(conflict.copyPath) else { return }
        try await history.preserve(path: conflict.copyPath, data: copy, reason: .beforeConflictResolution)
        // Edited while it was being preserved: the edit must not end in the trash unseen.
        guard try await current(conflict.copyPath).map(ContentHash.sha256Hex) == ContentHash.sha256Hex(copy) else {
            throw ConflictError.changedMeanwhile(conflict.copyPath)
        }
        try await local.trash(conflict.copyPath)
    }

    func expireResolvedConflicts() {
        let now = clock()
        state.conflicts.removeAll { conflict in
            guard let resolvedAt = conflict.resolvedAt else { return false }
            return now - resolvedAt > Self.resolvedConflictRetention
        }
    }
}

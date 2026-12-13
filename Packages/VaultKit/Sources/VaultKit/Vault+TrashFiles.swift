import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Something in the trash that is not a folder.
public struct TrashEntry: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case file
        /// A symbolic link: it is listed and removed as the link itself, never followed.
        case link
        case other
    }

    /// Path below the vault root, starting with `.trash/`.
    public var path: String
    public var kind: Kind
    public var size: Int64
    /// What identifies the item at the moment it was listed; a deletion refuses anything else.
    public var device: UInt64
    public var inode: UInt64
    /// When it got into the trash (see ``Vault/listTrash(now:)``).
    public var trashedAt: Date
}

/// Listing and deleting what is in `.trash/`. Everything walks the folders by descriptors opened with
/// `O_NOFOLLOW`, like the rest of VaultKit: a folder swapped for a link is refused by the kernel, and a link is
/// never followed.
/// What a deletion did.
public struct TrashDeletion: Sendable {
    /// How many entries were deleted for good.
    public var deleted = 0
    /// The first failure; the others were still tried.
    public var failure: (any Error)?
    /// How many times the ledger was read (once per call, whatever the number of entries).
    public var ledgerReads = 0
}

extension Vault {
    /// All files, links and other non-folders in the trash, newest first, with the moment each got into the trash
    /// (the rule is in ``TrashLedger``: never older than the move of its folder and never older than when this very
    /// path was first listed). Paths the ledger does not know are first seen `now`. Walking, folding the log into
    /// the snapshot and dropping the records of things that are gone happen in one go under the lock of the trash,
    /// so what is dropped is decided on what is really there. The ledger files themselves are not listed.
    public func listTrash(now: Date = Date()) throws -> [TrashEntry] {
        try withTrashLock { locked in try listTrash(now: now, locked: locked) }
    }

    private func listTrash(now: Date, locked: Bool) throws -> [TrashEntry] {
        let raw: [RawTrashEntry]
        var live: [String: TrashLedger.Identity] = [:]
        do {
            let root = try openDirectory([Self.trashFolderName], create: false, path: Self.trashFolderName)
            defer { close(root) }
            var found: [RawTrashEntry] = []
            try walkTrash(root, prefix: [], into: &found, identities: &live)
            raw = found
        } catch VaultError.notFound {
            return []
        }
        let moment = now.timeIntervalSince1970
        var ledger = loadTrashLedger()
        let before = ledger
        let keys = raw.map { VaultPath.folded($0.path) }
        // A record made for something else than what lies at its path now (its forget line was lost) is dropped.
        ledger.dropRecords(notMatching: live)
        var changed = false
        for (item, key) in zip(raw, keys) {
            let marked = ledger.markSeenIfNeeded(key, at: moment, identity: item.recordIdentity)
            changed = changed || marked
        }
        // A foreign (newer) ledger is not trusted and not written: everything is first seen `now`.
        var times: [String: Double] = [:]
        if ledger.isForeign {
            for key in keys { times[key] = moment }
        } else {
            ledger.prune(keeping: TrashLedger.withAncestors(of: keys))
            for key in keys { times[key] = ledger.time(for: key) ?? moment }
            if locked && (changed || ledger != before || logExists()) { try? storeTrashLedger(ledger) }
        }
        return zip(raw, keys).map { item, key in
            TrashEntry(
                path: item.path, kind: item.kind, size: item.size, device: item.device, inode: item.inode,
                trashedAt: Date(timeIntervalSince1970: times[key] ?? moment))
        }.sorted { ($0.trashedAt, $1.path) > ($1.trashedAt, $0.path) }
    }

    private func logExists() -> Bool {
        var info = stat()
        return lstat(rootURL.path + "/" + Self.trashFolderName + "/" + TrashLedger.logName, &info) == 0
    }

    /// Deletes the entry for good, but only if it is still the one that was listed. See
    /// ``deleteFromTrash(_:shouldContinue:)``; returns whether it was deleted.
    @discardableResult
    public func deleteFromTrash(_ entry: TrashEntry) throws -> Bool {
        let result = deleteFromTrash([entry])
        if let failure = result.failure { throw failure }
        return result.deleted == 1
    }

    /// Deletes the entries for good: one lock and one reading of the ledger for the whole batch, the identity of each
    /// entry is checked one by one right before it is deleted: the same device, inode, kind and size, and the ledger
    /// still gives the same moment. What is not that any more (restored, replaced, deleted meanwhile) is skipped. A
    /// link is removed, never followed. Without the lock nothing is deleted. `shouldContinue` is asked before each
    /// entry. A failure does not stop the others.
    public func deleteFromTrash(_ entries: [TrashEntry], shouldContinue: () -> Bool = { true }) -> TrashDeletion {
        deleteFromTrash(entries, chunkSize: Self.deletionChunkSize, shouldContinue: shouldContinue)
    }

    /// How many entries a deletion handles under one hold of the lock; between chunks the lock is released, so a
    /// waiting move to the trash or listing gets its turn.
    static var deletionChunkSize: Int { 500 }

    func deleteFromTrash(
        _ entries: [TrashEntry], chunkSize: Int, shouldContinue: () -> Bool = { true }
    ) -> TrashDeletion {
        var result = TrashDeletion()
        var start = 0
        while start < entries.count, shouldContinue() {
            let chunk = Array(entries[start..<min(start + max(chunkSize, 1), entries.count)])
            start += chunk.count
            do {
                try AtomicFile.withLock(at: trashLedgerLockPath) {
                    let ledger = loadTrashLedger()
                    result.ledgerReads += 1
                    var gone: [String] = []
                    for entry in chunk {
                        guard shouldContinue() else { break }
                        do {
                            if try deleteIfUnchanged(entry, ledger: ledger) {
                                result.deleted += 1
                                gone.append(entry.path)
                            }
                        } catch {
                            result.failure = result.failure ?? error
                        }
                    }
                    noteForgotten(gone)
                    let root = try? openDirectory([Self.trashFolderName], create: false, path: Self.trashFolderName)
                    if let root {
                        pruneEmptyFolders(in: root)
                        close(root)
                    }
                }
            } catch {
                result.failure = result.failure ?? error
            }
        }
        return result
    }

    private func deleteIfUnchanged(_ entry: TrashEntry, ledger: TrashLedger) throws -> Bool {
        guard let parts = try? VaultPath.validatedComponents(entry.path), parts.count >= 2,
            VaultPath.folded(parts[0]) == Self.trashFolderName, !(parts.count == 2 && TrashLedger.isReserved(parts[1]))
        else { throw VaultError.invalidPath(entry.path) }
        // A foreign ledger says nothing about the moment; the identity below is all there is to check.
        if !ledger.isForeign {
            guard let recorded = ledger.time(for: VaultPath.folded(entry.path)),
                abs(recorded - entry.trashedAt.timeIntervalSince1970) < 0.001
            else { return false }
        }
        let directory: Int32
        do {
            directory = try openDirectory(Array(parts.dropLast()), create: false, path: entry.path)
        } catch VaultError.notFound, VaultError.symbolicLink, VaultError.invalidPath {
            return false
        }
        defer { close(directory) }
        var info = stat()
        guard fstatat(directory, parts[parts.count - 1], &info, AT_SYMLINK_NOFOLLOW) == 0,
            Self.identity(of: info)
                == Identity(kind: entry.kind, size: entry.size, device: entry.device, inode: entry.inode)
        else { return false }
        guard unlinkat(directory, parts[parts.count - 1], 0) == 0 else {
            if errno == ENOENT { return false }
            throw VaultError.io(entry.path, AtomicFile.posixError())
        }
        return true
    }

    /// Removes the folders of the trash that have nothing in them, under the lock of the trash (which
    /// ``moveToTrash(_:at:)`` holds while it prepares and makes its move, so a folder it is about to use is never
    /// removed under it). Only `rmdir` (`unlinkat` with `AT_REMOVEDIR`) is used, which fails on a folder that is not
    /// empty, so something that arrives meanwhile is never lost. Without the lock nothing is done.
    public func removeEmptyTrashFolders() {
        try? AtomicFile.withLock(at: trashLedgerLockPath) {
            guard let root = try? openDirectory([Self.trashFolderName], create: false, path: Self.trashFolderName)
            else { return }
            defer { close(root) }
            pruneEmptyFolders(in: root)
        }
    }

    private func pruneEmptyFolders(in directory: Int32) {
        guard let names = try? Self.names(in: directory) else { return }
        for name in names {
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            else { continue }
            let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard child >= 0 else { continue }
            pruneEmptyFolders(in: child)
            close(child)
            _ = unlinkat(directory, name, AT_REMOVEDIR)
        }
    }

    // MARK: Walking

    private struct RawTrashEntry {
        var path: String
        var kind: TrashEntry.Kind
        var size: Int64
        var device: UInt64
        var inode: UInt64
        var recordIdentity: TrashLedger.Identity
    }

    private func walkTrash(
        _ directory: Int32, prefix: [String], into found: inout [RawTrashEntry],
        identities: inout [String: TrashLedger.Identity]
    ) throws {
        for name in try Self.names(in: directory).sorted() {
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            if info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) {
                let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { continue }
                defer { close(child) }
                let folder = ([Self.trashFolderName] + prefix + [name]).joined(separator: "/")
                identities[VaultPath.folded(folder)] = TrashLedger.Identity(info)
                try walkTrash(child, prefix: prefix + [name], into: &found, identities: &identities)
            } else {
                if prefix.isEmpty && TrashLedger.isReserved(name) { continue }
                let entryIdentity = Self.identity(of: info)
                let path = ([Self.trashFolderName] + prefix + [name]).joined(separator: "/")
                identities[VaultPath.folded(path)] = TrashLedger.Identity(info)
                found.append(
                    RawTrashEntry(
                        path: path, kind: entryIdentity.kind,
                        size: entryIdentity.size, device: entryIdentity.device, inode: entryIdentity.inode,
                        recordIdentity: TrashLedger.Identity(info)))
            }
        }
    }

    private struct Identity: Equatable {
        var kind: TrashEntry.Kind
        var size: Int64
        var device: UInt64
        var inode: UInt64
    }

    private static func identity(of info: stat) -> Identity {
        let kind: TrashEntry.Kind
        switch info.st_mode & mode_t(S_IFMT) {
        case mode_t(S_IFREG): kind = .file
        case mode_t(S_IFLNK): kind = .link
        default: kind = .other
        }
        return Identity(
            kind: kind, size: Int64(info.st_size), device: UInt64(truncatingIfNeeded: info.st_dev),
            inode: UInt64(info.st_ino))
    }

    private static func names(in directory: Int32) throws -> [String] {
        let copy = dup(directory)
        guard copy >= 0, let stream = fdopendir(copy) else {
            let failure = AtomicFile.posixError()
            if copy >= 0 { close(copy) }
            throw VaultError.io(Self.trashFolderName, failure)
        }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names
    }
}

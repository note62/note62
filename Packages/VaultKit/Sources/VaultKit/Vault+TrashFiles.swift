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
    /// The path the item had before it was trashed, when the trash noted it (a move through `moveToTrash`); `nil` for an
    /// item that went there another way or before this was noted. The name in the trash can differ from it.
    public var origin: String?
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
    /// How many folders of the trash were listed to find the names that fold to the same path (once per folder
    /// and chunk, whatever the number of entries in it).
    public var directoryReads = 0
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
        var isComplete = true
        do {
            let root = try openDirectory([Self.trashFolderName], create: false, path: Self.trashFolderName)
            defer { close(root) }
            var found: [RawTrashEntry] = []
            try walkTrash(root, prefix: [], into: &found, identities: &live, isComplete: &isComplete)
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
            let marked = ledger.markSeenIfNeeded(key, at: moment, identity: live[key] ?? item.recordIdentity)
            changed = changed || marked
        }
        // A foreign (newer) ledger is not trusted and not written: everything is first seen `now`.
        var times: [String: Double] = [:]
        if ledger.isForeign {
            for key in keys { times[key] = moment }
        } else {
            // An empty folder is there too: the undo and the mark of an empty journal need to know where it was.
            // What is in a folder that could not be read is not known to be gone.
            if isComplete { ledger.prune(keeping: TrashLedger.withAncestors(of: keys).union(live.keys)) }
            for key in keys { times[key] = ledger.time(for: key) ?? moment }
            if locked && (changed || ledger != before || logExists()) { try? storeTrashLedger(ledger) }
        }
        if locked { pruneTrashedJournals() }
        return zip(raw, keys).map { item, key in
            TrashEntry(
                path: item.path, kind: item.kind, size: item.size, device: item.device, inode: item.inode,
                trashedAt: Date(timeIntervalSince1970: times[key] ?? moment),
                origin: ledger.isForeign
                    ? nil : ledger.origin(ofTrashed: Array(VaultPath.components(item.path).dropFirst()), live: live))
        }.sorted { ($0.trashedAt, $1.path) > ($1.trashedAt, $0.path) }
    }

    private func logExists() -> Bool {
        var info = stat()
        return lstat(rootURL.path + "/" + Self.trashFolderName + "/" + TrashLedger.logName, &info) == 0
    }

    /// Deletes the entry for good, but only if it is still the one that was listed. See
    /// ``deleteFromTrash(_:requireRecord:shouldContinue:)``; returns whether it was deleted.
    @discardableResult
    public func deleteFromTrash(_ entry: TrashEntry, requireRecord: Bool = true) throws -> Bool {
        let result = deleteFromTrash([entry], requireRecord: requireRecord)
        if let failure = result.failure { throw failure }
        return result.deleted == 1
    }

    /// Deletes the entries for good: one lock for the whole batch (released between chunks of
    /// ``deletionChunkSize``), and the identity of each entry is checked one by one right before it is deleted: the
    /// same device, inode, kind and size, and the ledger gives the same moment. The ledger is read again whenever
    /// its log changed, so a move to the trash that did not wait for the lock is seen. What is not the listed item
    /// any more (restored, replaced, trashed again, deleted meanwhile) is skipped. A link is removed, never
    /// followed. Without the lock nothing is deleted. `shouldContinue` is asked before each entry. A failure does
    /// not stop the others.
    ///
    /// `requireRecord`: the emptying by age (which relies on the moment) needs a record that is valid for the item
    /// now. A deletion the user confirmed by name does not: when the ledger could not be written (or has nothing
    /// valid for the item) the item is deleted by its identity alone, but never against a record that says it
    /// is another moment than the one that was listed.
    public func deleteFromTrash(
        _ entries: [TrashEntry], requireRecord: Bool = true, shouldContinue: () -> Bool = { true }
    ) -> TrashDeletion {
        deleteFromTrash(
            entries, chunkSize: Self.deletionChunkSize, requireRecord: requireRecord, shouldContinue: shouldContinue)
    }

    /// How many entries a deletion handles under one hold of the lock; between chunks the lock is released, so a
    /// waiting move to the trash or listing gets its turn.
    static var deletionChunkSize: Int { 500 }

    func deleteFromTrash(
        _ entries: [TrashEntry], chunkSize: Int, requireRecord: Bool = true, shouldContinue: () -> Bool = { true }
    ) -> TrashDeletion {
        var result = TrashDeletion()
        for chunk in Self.chunks(of: entries, size: chunkSize) {
            guard shouldContinue() else { break }
            do {
                try AtomicFile.withLock(at: trashLedgerLockPath) {
                    var logSize = trashLogSize()
                    var ledger = loadTrashLedger()
                    result.ledgerReads += 1
                    var gone: [String] = []
                    var names = NameIndex()
                    // Whether the ledger allows each entry is decided for the whole chunk before anything is
                    // deleted: deleting one member of a group of paths that fold to one key changes the group, which
                    // must not make the record of the others invalid half way. A ledger read again later (the log
                    // changed) is decided again, on what is there then.
                    var allowed: [Bool?] = chunk.map {
                        try? recordAllows($0, ledger: ledger, requireRecord: requireRecord, names: &names)
                    }
                    for (index, entry) in chunk.enumerated() {
                        guard shouldContinue() else { break }
                        // A note or a forgetting appended meanwhile (a move that did not wait for the lock) may
                        // be about this very item: never decide on a ledger older than the log.
                        let size = trashLogSize()
                        if size != logSize {
                            logSize = size
                            ledger = loadTrashLedger()
                            result.ledgerReads += 1
                            names = NameIndex()
                            allowed = Array(repeating: nil, count: chunk.count)
                        }
                        do {
                            let permitted =
                                try allowed[index]
                                ?? recordAllows(entry, ledger: ledger, requireRecord: requireRecord, names: &names)
                            if permitted, try deleteIfUnchanged(entry) {
                                result.deleted += 1
                                gone.append(entry.path)
                            }
                        } catch {
                            result.failure = result.failure ?? error
                        }
                    }
                    result.directoryReads += names.reads
                    noteForgotten(gone)
                }
            } catch {
                result.failure = result.failure ?? error
            }
        }
        // Empty folders go once at the end, not between chunks: removing one would change the identity of a group
        // of folders that fold to one path, which the records of the entries of a later chunk were made for.
        if !entries.isEmpty { removeEmptyTrashFolders() }
        return result
    }

    /// Cuts the entries into chunks of about `size`, but never between entries whose paths fold to one key (on a
    /// file system that tells letters' case `.trash/Dir/a.md` and `.trash/dir/a.md` share one record, which the
    /// forgetting after the first of them would take away from the other).
    static func chunks(of entries: [TrashEntry], size: Int) -> [[TrashEntry]] {
        var order: [String] = []
        var groups: [String: [TrashEntry]] = [:]
        for entry in entries {
            let key = VaultPath.folded(entry.path)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(entry)
        }
        var chunks: [[TrashEntry]] = []
        var current: [TrashEntry] = []
        for key in order {
            current += groups[key] ?? []
            if current.count >= max(size, 1) {
                chunks.append(current)
                current = []
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// Whether the ledger lets the entry be deleted: the record of its moment (and of the folders above it) is
    /// valid for what lies on the way now, and says the moment that was listed.
    private func recordAllows(
        _ entry: TrashEntry, ledger: TrashLedger, requireRecord: Bool, names: inout NameIndex
    ) throws -> Bool {
        let parts = try Self.trashParts(of: entry)
        // A foreign ledger says nothing about the moment; the identity of the entry is all there is to check.
        guard !ledger.isForeign else { return true }
        // What lies on the way to the item now, with the identities by folded path (as when listed).
        let directory: Int32
        let live: [String: TrashLedger.Identity]
        do {
            (directory, live) = try openTrashChain(parts, names: &names)
        } catch VaultError.notFound, VaultError.symbolicLink, VaultError.invalidPath {
            return false
        }
        close(directory)
        if let recorded = ledger.time(for: VaultPath.folded(entry.path), live: live) {
            return abs(recorded - entry.trashedAt.timeIntervalSince1970) < 0.001
        }
        return !requireRecord
    }

    private static func trashParts(of entry: TrashEntry) throws -> [String] {
        guard let parts = try? VaultPath.validatedComponents(entry.path), parts.count >= 2,
            VaultPath.folded(parts[0]) == Self.trashFolderName, !TrashLedger.isReserved(parts[1])
        else { throw VaultError.invalidPath(entry.path) }
        return parts
    }

    private func deleteIfUnchanged(_ entry: TrashEntry) throws -> Bool {
        let parts = try Self.trashParts(of: entry)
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

    /// The names of the folders met in a batch, grouped by their folded form: a folder is listed once however
    /// many of its entries are deleted. The batch holds the lock of the trash, and what a move that did not wait
    /// for it adds meanwhile is another item, which cannot change what is decided about the listed ones, so the
    /// index is only dropped when the ledger is read again.
    struct NameIndex {
        private var folders: [String: [String: [String]]] = [:]
        private(set) var reads = 0

        /// The names in the folder `directory` (which lies at `path`, the path of the item being looked at,
        /// whose last component is `name`) that fold to the same as `name`.
        mutating func group(of name: String, in directory: Int32, at path: String) throws -> [String] {
            let folder = VaultPath.parent(of: path)
            if folders[folder] == nil {
                var groups: [String: [String]] = [:]
                for sibling in try Vault.names(in: directory) {
                    groups[VaultPath.folded(sibling), default: []].append(sibling)
                }
                folders[folder] = groups
                reads += 1
            }
            return folders[folder]?[VaultPath.folded(name)] ?? []
        }
    }

    /// Opens the folder that holds the item (by descriptors, `O_NOFOLLOW`) and tells the identity of every
    /// component on the way, by folded path, exactly as ``listTrash(now:)`` keys them (both go through
    /// ``addIdentity(of:at:to:)``): everything on a file system that tells letters' case whose path folds to the
    /// same key is one group, however many real folders (`Dir` and `dir`) it is spread over, so the folders of
    /// every level are followed as a set, not as the one chain of the item.
    func openTrashChain(
        _ parts: [String], names: inout NameIndex
    ) throws -> (Int32, [String: TrashLedger.Identity]) {
        struct Level {
            var descriptor: Int32
            var path: String
            /// The folder that is on the real path of the item.
            var isOnItsPath: Bool
        }
        var identities: [String: TrashLedger.Identity] = [:]
        let root = try openDirectory([Self.trashFolderName], create: false, path: parts.joined(separator: "/"))
        var levels = [Level(descriptor: root, path: Self.trashFolderName, isOnItsPath: true)]
        func closeAll(_ levels: [Level]) { for level in levels { close(level.descriptor) } }
        for index in 1..<parts.count {
            let name = parts[index]
            let isLast = index == parts.count - 1
            var next: [Level] = []
            do {
                for level in levels {
                    let siblings = try names.group(of: name, in: level.descriptor, at: level.path + "/" + name)
                    for sibling in siblings {
                        var info = stat()
                        guard fstatat(level.descriptor, sibling, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
                        let path = level.path + "/" + sibling
                        Self.addIdentity(of: info, at: path, to: &identities)
                        guard !isLast, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) else { continue }
                        let child = openat(level.descriptor, sibling, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                        guard child >= 0 else { continue }
                        next.append(
                            Level(descriptor: child, path: path, isOnItsPath: level.isOnItsPath && sibling == name))
                    }
                }
                if isLast {
                    guard let holder = levels.first(where: \.isOnItsPath) else {
                        throw VaultError.notFound(parts.joined(separator: "/"))
                    }
                    let kept = dup(holder.descriptor)
                    guard kept >= 0 else { throw VaultError.io(path: parts.joined(separator: "/"), message: "dup") }
                    closeAll(levels)
                    return (kept, identities)
                }
                guard next.contains(where: \.isOnItsPath) else {
                    throw VaultError.notFound(parts.joined(separator: "/"))
                }
            } catch {
                closeAll(levels)
                closeAll(next)
                throw error
            }
            closeAll(levels)
            levels = next
        }
        closeAll(levels)
        throw VaultError.notFound(parts.joined(separator: "/"))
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
            pruneTrashedJournals()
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

    /// Where the things in the trash come from, by the notes of the ledger.
    func trashOrigins() -> TrashOrigins {
        var origins = TrashOrigins()
        var raw: [RawTrashEntry] = []
        var live: [String: TrashLedger.Identity] = [:]
        var isComplete = true
        do {
            let root = try openDirectory([Self.trashFolderName], create: false, path: Self.trashFolderName)
            defer { close(root) }
            try walkTrash(root, prefix: [], into: &raw, identities: &live, isComplete: &isComplete)
        } catch VaultError.notFound {
            return origins
        } catch {
            origins.hasUnknown = true
            return origins
        }
        let ledger = loadTrashLedger()
        // What could not be read counts as something of any journal; so does a folder without a file when a newer
        // version wrote the notes.
        origins.hasUnknown = !isComplete || ledger.isIncomplete || (ledger.isForeign && !live.isEmpty)
        origins.present = Set(live.keys)
        for (key, record) in ledger.moved where live[key] == record.identity {
            guard let origin = record.origin.map(JournalStore.comparable) else { continue }
            origins.known.insert(origin)
            origins.folders.append((origin, key))
        }
        for item in raw {
            let below = Array(VaultPath.components(item.path).dropFirst())
            if let origin = ledger.origin(ofTrashed: below, live: live) {
                origins.known.insert(JournalStore.comparable(origin))
            } else {
                origins.hasUnknown = true
            }
        }
        return origins
    }

    private struct RawTrashEntry {
        var path: String
        var kind: TrashEntry.Kind
        var size: Int64
        var device: UInt64
        var inode: UInt64
        var recordIdentity: TrashLedger.Identity
    }

    /// `isComplete` becomes false when something is there and cannot be looked at (it is left out).
    private func walkTrash(
        _ directory: Int32, prefix: [String], into found: inout [RawTrashEntry],
        identities: inout [String: TrashLedger.Identity], isComplete: inout Bool
    ) throws {
        for name in try Self.names(in: directory).sorted() {
            var info = stat()
            if prefix.isEmpty && TrashLedger.isReserved(name) { continue }
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno != ENOENT { isComplete = false }
                continue
            }
            if info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) {
                let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if child < 0 && errno == ENOENT { continue }
                let folder = ([Self.trashFolderName] + prefix + [name]).joined(separator: "/")
                Self.addIdentity(of: info, at: folder, to: &identities)
                guard child >= 0 else {
                    isComplete = false
                    continue
                }
                defer { close(child) }
                try walkTrash(
                    child, prefix: prefix + [name], into: &found, identities: &identities, isComplete: &isComplete)
            } else {
                let entryIdentity = Self.identity(of: info)
                let path = ([Self.trashFolderName] + prefix + [name]).joined(separator: "/")
                Self.addIdentity(of: info, at: path, to: &identities)
                found.append(
                    RawTrashEntry(
                        path: path, kind: entryIdentity.kind,
                        size: entryIdentity.size, device: entryIdentity.device, inode: entryIdentity.inode,
                        recordIdentity: TrashLedger.Identity(info)))
            }
        }
    }

    /// Notes the identity of what lies at `path` under its folded key; several items whose paths fold to one key
    /// are one group, with one combined identity. The only place that decides this, for the listing (which walks
    /// everything) and for the deletion (which looks at the way to one item).
    static func addIdentity(
        of info: stat, at path: String, to identities: inout [String: TrashLedger.Identity]
    ) {
        let key = VaultPath.folded(path)
        let identity = TrashLedger.Identity(info)
        identities[key] = identities[key].map { $0.combined(with: identity) } ?? identity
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

    fileprivate static func names(in directory: Int32) throws -> [String] {
        let copy = dup(directory)
        guard copy >= 0, let stream = fdopendir(copy) else {
            let failure = AtomicFile.posixError()
            if copy >= 0 { close(copy) }
            throw VaultError.io(Self.trashFolderName, failure)
        }
        defer { closedir(stream) }
        var names: [String] = []
        while true {
            errno = 0
            guard let entry = readdir(stream) else {
                // A folder read half way is not one with fewer items.
                guard errno == 0 else { throw VaultError.io(Self.trashFolderName, AtomicFile.posixError()) }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names
    }
}

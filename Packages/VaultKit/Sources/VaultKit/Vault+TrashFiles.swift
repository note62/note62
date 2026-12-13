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
extension Vault {
    /// All files, links and other non-folders in the trash, newest first, with the moment each got into the trash.
    /// Things the ledger (`.trash-times.json`) does not know yet are first seen `now` and recorded; records of
    /// things that are gone are dropped. The ledger itself is not listed.
    public func listTrash(now: Date = Date()) throws -> [TrashEntry] {
        let raw: [RawTrashEntry]
        do {
            let root = try openDirectory([Self.trashFolderName], create: false, path: Self.trashFolderName)
            defer { close(root) }
            var found: [RawTrashEntry] = []
            try walkTrash(root, prefix: [], into: &found)
            raw = found
        } catch VaultError.notFound {
            return []
        }
        let paths = raw.map(\.path)
        var times: [String: Double] = [:]
        let moment = now.timeIntervalSince1970
        func resolve(_ ledger: inout TrashLedger) -> Bool {
            let before = ledger
            ledger.keep(only: paths)
            for path in paths {
                if let known = ledger.time(covering: path) {
                    times[path] = known
                } else {
                    ledger.setUnknown(path, to: moment)
                    times[path] = moment
                }
            }
            return ledger != before
        }
        // Without the lock (or a place to write) the moment is only `now`, so nothing is emptied sooner.
        if (try? updateTrashLedger({ resolve(&$0) })) == nil {
            var ledger = readTrashLedger()
            _ = resolve(&ledger)
        }
        return raw.map { item in
            TrashEntry(
                path: item.path, kind: item.kind, size: item.size, device: item.device, inode: item.inode,
                trashedAt: Date(timeIntervalSince1970: times[item.path] ?? moment))
        }.sorted { ($0.trashedAt, $1.path) > ($1.trashedAt, $0.path) }
    }

    /// Deletes the entry for good, but only if it is still the one that was listed (same device, inode, kind and
    /// size, and the ledger still gives the same moment). Returns `false` when it is not (it was restored,
    /// replaced or deleted meanwhile) and nothing was deleted. A link is removed, never followed.
    @discardableResult
    public func deleteFromTrash(_ entry: TrashEntry) throws -> Bool {
        guard let parts = try? VaultPath.validatedComponents(entry.path), parts.count >= 2,
            VaultPath.folded(parts[0]) == Self.trashFolderName, !(parts.count == 2 && parts[1] == TrashLedger.fileName)
        else { throw VaultError.invalidPath(entry.path) }
        return try AtomicFile.withLock(at: trashLedgerLockPath) {
            let ledger = readTrashLedger()
            guard let recorded = ledger.time(covering: entry.path),
                abs(recorded - entry.trashedAt.timeIntervalSince1970) < 0.001
            else { return false }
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
    }

    /// Removes the folders of the trash that have nothing in them. Only `rmdir` (`unlinkat` with `AT_REMOVEDIR`) is
    /// used, which fails on a folder that is not empty, so something that arrives meanwhile is never lost.
    public func removeEmptyTrashFolders() {
        guard let root = try? openDirectory([Self.trashFolderName], create: false, path: Self.trashFolderName) else {
            return
        }
        defer { close(root) }
        pruneEmptyFolders(in: root)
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
    }

    private func walkTrash(_ directory: Int32, prefix: [String], into found: inout [RawTrashEntry]) throws {
        for name in try Self.names(in: directory).sorted() {
            var info = stat()
            guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            if info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR) {
                let child = openat(directory, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { continue }
                defer { close(child) }
                try walkTrash(child, prefix: prefix + [name], into: &found)
            } else {
                if prefix.isEmpty && name == TrashLedger.fileName { continue }
                let entryIdentity = Self.identity(of: info)
                found.append(
                    RawTrashEntry(
                        path: ([Self.trashFolderName] + prefix + [name]).joined(separator: "/"),
                        kind: entryIdentity.kind,
                        size: entryIdentity.size, device: entryIdentity.device, inode: entryIdentity.inode))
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

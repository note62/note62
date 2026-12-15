import Foundation
import LockKit
import VaultKit

/// A file on the local side, as the scan sees it.
public struct LocalFileInfo: Sendable, Equatable {
    public var path: String
    public var size: Int64
    /// Modification time, seconds since 1970.
    public var modified: Double

    public init(path: String, size: Int64, modified: Double) {
        self.path = path
        self.size = size
        self.modified = modified
    }
}

/// The local scan could not read everything, so it does not say which files exist.
public enum LocalScanError: Error, Equatable, Sendable {
    case incomplete(unreadable: [String])
}

/// The engine's view of the local files. The engine never touches the file system directly: the app uses
/// ``VaultLocalStore``, tests use ``InMemoryLocalStore``.
public protocol SyncLocalStore: Sendable {
    /// All synchronizable files (the store leaves out what the vault ignores).
    func scan() async throws -> [LocalFileInfo]
    func stat(_ path: String) async throws -> LocalFileInfo?
    func read(_ path: String) async throws -> Data
    /// Atomically replaces the file when its current content has `expectedHash` (`nil`: the file must not exist).
    /// Returns `false`, without writing, when the file is different (the user changed it meanwhile).
    func write(_ data: Data, to path: String, expectedHash: String?) async throws -> Bool
    /// Moves without overwriting; throws when the destination exists.
    func move(from source: String, to destination: String) async throws
    /// Moves the file into the vault trash (recoverable).
    func trash(_ path: String) async throws
    /// Whether the store leaves `path` out of its scans on purpose (the vault's ignore rules). The engine then
    /// does not decide anything about it: an ignored file is neither uploaded, downloaded nor deleted, and a file
    /// that was synchronized before it was ignored is not taken for a deleted one.
    func isIgnored(_ path: String) -> Bool
    /// Removes the file for good, without the vault trash. Only for what must not be kept readable anywhere: the
    /// plain file whose encrypted twin has arrived (see ``SyncLockSupport``). The default is the trash.
    func erase(_ path: String) async throws
    /// Removes the file for good like ``erase(_:)``, but only while its content has the SHA-256 `hash`, checked in the
    /// same step as the removal: a save that comes in between is never erased. Returns `false` (and keeps the file)
    /// when the content differs.
    func erase(_ path: String, ifContentHash hash: String) async throws -> Bool
    /// Keeps `data` (the content of `path`, already encrypted) in a local backup that is neither synchronized nor
    /// indexed, with the time it was made. Called before ``erase(_:)``: a file is not removed for good unless this
    /// succeeded. The default throws, so a store without a backup never erases.
    func keepErasedCopy(_ data: Data, of path: String, at date: Date) async throws
    /// Removes the backups made before `cutoff`.
    func removeErasedCopies(olderThan cutoff: Date) async throws
}

/// A store that cannot keep the backup of an erased file.
public struct NoErasedCopyStore: Error, Equatable, Sendable {}

extension SyncLocalStore {
    public func isIgnored(_ path: String) -> Bool { false }
    public func erase(_ path: String) async throws { try await trash(path) }
    public func erase(_ path: String, ifContentHash hash: String) async throws -> Bool {
        guard ContentHash.sha256Hex(try await read(path)) == hash else { return false }
        try await erase(path)
        return true
    }
    public func keepErasedCopy(_ data: Data, of path: String, at date: Date) async throws { throw NoErasedCopyStore() }
    public func removeErasedCopies(olderThan cutoff: Date) async throws {}
}

/// The local backup of files that were removed for good because a lock record of another device said so
/// (`.note62/lock-erased/<time>-<name>.n62lock`). Not a synchronized path, not in the vault tree, not indexed.
enum ErasedCopyNames {
    static let folder = ".note62/lock-erased"

    static func stamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
            parts.minute ?? 0, parts.second ?? 0)
    }

    /// The longest file name (in UTF-8 bytes) the file systems of the apps take.
    static let maxNameBytes = 255

    /// `<time>-<name>.n62lock` where `name` is the last path component (a protected note or attachment keeps its
    /// own `.n62lock` suffix only once). A long `name` is cut at a whole character so that the backup name, with the
    /// time, the counter and the suffix, stays within ``maxNameBytes``.
    static func fileName(for path: String, at date: Date, counter: Int = 0) -> String {
        let suffix = counter == 0 ? "" : "-\(counter)"
        let prefix = "\(stamp(date))-"
        let budget = maxNameBytes - prefix.utf8.count - suffix.utf8.count - ".n62lock".utf8.count
        var name = ""
        var bytes = 0
        for character in VaultPath.name(of: path) {
            bytes += character.utf8.count
            guard bytes <= budget else { break }
            name.append(character)
        }
        return "\(prefix)\(name)\(suffix).n62lock"
    }

    /// The time in a file name, `nil` for a name that is not a backup of this kind.
    static func date(of name: String) -> Date? {
        let digits = name.prefix(16)
        guard digits.count == 16, name.dropFirst(16).hasPrefix("-"), name.hasSuffix(".n62lock") else { return nil }
        let parts = Array(digits)
        guard parts[8] == "T", parts[15] == "Z" else { return nil }
        let numbers = (digits.prefix(8) + digits.dropFirst(9).prefix(6)).compactMap(\.wholeNumberValue)
        guard numbers.count == 14 else { return nil }
        func value(_ range: Range<Int>) -> Int { numbers[range].reduce(0) { $0 * 10 + $1 } }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        return calendar.date(
            from: DateComponents(
                year: value(0..<4), month: value(4..<6), day: value(6..<8), hour: value(8..<10),
                minute: value(10..<12), second: value(12..<14)))
    }
}

/// The lock journal of a vault (`docs/16-zamcene-poznamky.md`) lives in `.note62/lock-journal/`, which the vault
/// hides from its own API. These are the only files of `.note62/` a store may hand to the engine, and only when
/// lock journal support is switched on.
enum LockJournalPaths {
    static let folder = ".note62/lock-journal/"

    /// `.note62/lock-journal/<name>.json` and `.note62/lock-journal/acks/<name>.json`, plain names only.
    static func isJournalFile(_ path: String) -> Bool {
        guard path.hasPrefix(folder) else { return false }
        var rest = Substring(path.dropFirst(folder.count))
        if rest.hasPrefix("acks/") { rest = rest.dropFirst(5) }
        return rest.hasSuffix(".json") && rest.count > 5 && !rest.hasPrefix(".")
            && rest.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }

    static func isAck(_ path: String) -> Bool { path.hasPrefix(folder + "acks/") }
}

/// ``SyncLocalStore`` over a ``Vault``: scanning, moves and the trash are the vault's, bytes are written atomically
/// (temporary file and rename, `Data.write(options: .atomic)`).
///
/// The check of `expectedHash` and the replacement are not one atomic step against other processes; the window is
/// a few milliseconds and the replaced content is kept in the history by the engine before the write.
public struct VaultLocalStore: SyncLocalStore {
    private let vault: Vault
    private let syncsLockJournal: Bool

    /// - Parameter syncsLockJournal: also hands `.note62/lock-journal/*.json` to the engine (the engine then
    ///   processes the records of the other devices before it compares paths).
    public init(vault: Vault, syncsLockJournal: Bool = false) {
        self.vault = vault
        self.syncsLockJournal = syncsLockJournal
    }

    private func isJournal(_ path: String) -> Bool {
        syncsLockJournal && LockJournalPaths.isJournalFile(path)
    }

    /// The URL of a journal file, or `nil` when the journal folder (or a parent) is a symbolic link.
    private func journalURL(_ path: String) throws -> URL {
        guard LockJournalPaths.isJournalFile(path) else { throw VaultError.invalidPath(path) }
        var url = vault.rootURL
        for component in path.split(separator: "/").dropLast() {
            url.appendPathComponent(String(component), isDirectory: true)
            let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            if type == .typeSymbolicLink { throw VaultError.symbolicLink(path) }
        }
        return url.appendingPathComponent(VaultPath.name(of: path))
    }

    /// The journal files, and the journal folders that exist but could not be listed. A folder that is not there
    /// has no files; one that cannot be read must not look empty, or the engine would take its records for deleted
    /// and delete them on the server.
    private func journalFiles() -> (files: [LocalFileInfo], unreadable: [String]) {
        guard syncsLockJournal else { return ([], []) }
        var files: [LocalFileInfo] = []
        var unreadable: [String] = []
        for folder in ["", "acks/"] {
            let relative = LockJournalPaths.folder + folder
            guard let url = try? journalURL(relative + "x.json").deletingLastPathComponent() else {
                unreadable.append(relative)
                continue
            }
            let names: [String]
            do {
                names = try FileManager.default.contentsOfDirectory(atPath: url.path)
            } catch {
                if Self.isMissing(error) { continue }
                unreadable.append(relative)
                continue
            }
            for name in names.sorted() where LockJournalPaths.isJournalFile(relative + name) {
                if let info = journalInfo(relative + name) { files.append(info) }
            }
        }
        return (files, unreadable)
    }

    private static func isMissing(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain { return error.code == NSFileReadNoSuchFileError }
        return error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT)
    }

    private func journalInfo(_ path: String) -> LocalFileInfo? {
        guard let url = try? journalURL(path),
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            attributes[.type] as? FileAttributeType == .typeRegular
        else { return nil }
        return LocalFileInfo(
            path: path, size: (attributes[.size] as? NSNumber)?.int64Value ?? 0,
            modified: (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)
    }

    public func scan() async throws -> [LocalFileInfo] {
        let tree = try vault.scan()
        // A folder or file the walk could not read is missing from the result, not deleted: a scan that is not
        // complete must not reach the engine, or it would delete the unreadable files on the server.
        let files = tree.files.map {
            LocalFileInfo(path: $0.path, size: $0.size, modified: $0.modified?.timeIntervalSince1970 ?? 0)
        }
        let journal = journalFiles()
        return try Self.requireComplete(
            files + journal.files,
            unreadable: tree.issues.filter { $0.kind == .unreadable }.map(\.path) + journal.unreadable)
    }

    /// The files of a scan, or ``LocalScanError/incomplete(unreadable:)`` when the scan could not read everything.
    static func requireComplete(_ files: [LocalFileInfo], unreadable: [String]) throws -> [LocalFileInfo] {
        if !unreadable.isEmpty { throw LocalScanError.incomplete(unreadable: unreadable.sorted()) }
        return files
    }

    public func stat(_ path: String) async throws -> LocalFileInfo? {
        if isJournal(path) { return journalInfo(path) }
        let url = try vault.url(for: path)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            attributes[.type] as? FileAttributeType == .typeRegular
        else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return LocalFileInfo(path: path, size: size, modified: modified)
    }

    public func read(_ path: String) async throws -> Data {
        let url = isJournal(path) ? try journalURL(path) : try vault.url(for: path)
        do {
            return try Data(contentsOf: url)
        } catch {
            let missing = (error as NSError).code == NSFileReadNoSuchFileError
            if missing || !FileManager.default.fileExists(atPath: url.path) {
                throw VaultError.notFound(path)
            }
            throw VaultError.io(path: path, message: error.localizedDescription)
        }
    }

    /// A folder with no file anywhere below it, except Finder's `.DS_Store` and `._*` files (what the deletion of its files leaves behind) is removed, so that a
    /// file of the same name can take its place; nothing is lost with it. The folders go bottom-up with `rmdir`,
    /// which refuses a folder that is not empty: a file saved there after the listing is never deleted (it was not
    /// synchronized or put into the history), and the replacement waits for the next run (`false`).
    private static func isFinderJunk(_ name: String) -> Bool { name == ".DS_Store" || name.hasPrefix("._") }

    static func removeFolderWithoutFiles(at url: URL, beforeRemoving: () -> Void = {}) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue,
            let walker = FileManager.default.enumerator(
                at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [])
        else { return false }
        var folders = [url]
        var junk: [URL] = []
        for case let entry as URL in walker {
            let isFolder = (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isFolder {
                folders.append(entry)
            } else if Self.isFinderJunk(entry.lastPathComponent) {
                junk.append(entry)
            } else {
                return false
            }
        }
        beforeRemoving()
        // Finder's `.DS_Store` and the `._*` files of foreign volumes are no notes and are never synchronized, but
        // they keep a folder from being empty.
        for file in junk { unlink(file.path) }
        // Children have longer paths than their parents, so the longest paths come first.
        for folder in folders.sorted(by: { $0.path.count > $1.path.count }) where rmdir(folder.path) != 0 {
            return false
        }
        return true
    }

    public func write(_ data: Data, to path: String, expectedHash: String?) async throws -> Bool {
        // A journal file (the acknowledgement of this device above all) is compared and replaced while the lock
        // journal of this process writes none: an editor save that carries rewrite stamps over in between would
        // otherwise be overwritten by the older merge (docs/16).
        guard isJournal(path) else { return try writeNow(data, to: path, expectedHash: expectedHash) }
        return try LockJournalStorage.whileAcknowledgementsWait {
            try writeNow(data, to: path, expectedHash: expectedHash)
        }
    }

    private func writeNow(_ data: Data, to path: String, expectedHash: String?) throws -> Bool {
        let url = isJournal(path) ? try journalURL(path) : try vault.url(for: path)
        var exists = FileManager.default.fileExists(atPath: url.path)
        if exists && expectedHash == nil && !isJournal(path) && Self.removeFolderWithoutFiles(at: url) {
            exists = false
        }
        switch (expectedHash, exists) {
        case (nil, true): return false
        case (let expected?, false):
            _ = expected
            return false
        case (let expected?, true):
            guard let current = try? Data(contentsOf: url), ContentHash.sha256Hex(current) == expected else {
                return false
            }
        case (nil, false):
            let parent = VaultPath.parent(of: path)
            if isJournal(path) {
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            } else if !parent.isEmpty {
                try vault.createDirectory(at: parent)
            }
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw VaultError.io(path: path, message: error.localizedDescription)
        }
        return true
    }

    public func move(from source: String, to destination: String) async throws {
        guard !isJournal(source), !isJournal(destination) else { throw VaultError.invalidPath(source) }
        try vault.move(from: source, to: destination)
    }

    public func trash(_ path: String) async throws {
        // A journal record that was deleted elsewhere (pruned) is just removed: it is metadata, not content.
        if isJournal(path) { return try await erase(path) }
        try vault.moveToTrash(path)
    }

    /// The file is moved aside (a hidden name in its folder) in one atomic step and what was moved is checked
    /// afterwards: on a difference it is put back, so a save that came in between stays. If the name was taken again
    /// meanwhile, the moved file stays aside under its hidden name and the call throws: nothing is removed.
    public func erase(_ path: String, ifContentHash hash: String) async throws -> Bool {
        guard !isJournal(path) else { throw VaultError.invalidPath(path) }
        let url = try vault.url(for: path)
        // A name of its own that fits the limit of a name whatever the length of the original one.
        let aside = url.deletingLastPathComponent().appendingPathComponent(
            ".\(UUID().uuidString.lowercased()).erasing")
        do {
            try FileManager.default.moveItem(at: url, to: aside)
        } catch {
            if !FileManager.default.fileExists(atPath: url.path) { throw VaultError.notFound(path) }
            throw VaultError.io(path: path, message: error.localizedDescription)
        }
        guard let data = try? Data(contentsOf: aside), ContentHash.sha256Hex(data) == hash else {
            do {
                try FileManager.default.moveItem(at: aside, to: url)
            } catch {
                throw VaultError.io(path: path, message: "kept aside as \(aside.lastPathComponent)")
            }
            return false
        }
        try? FileManager.default.removeItem(at: aside)
        return true
    }

    public func erase(_ path: String) async throws {
        let url = isJournal(path) ? try journalURL(path) : try vault.url(for: path)
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            if !FileManager.default.fileExists(atPath: url.path) { throw VaultError.notFound(path) }
            throw VaultError.io(path: path, message: error.localizedDescription)
        }
    }

    public func isIgnored(_ path: String) -> Bool {
        if isJournal(path) { return false }
        return vault.isExcluded(path, isDirectory: false)
    }

    private var erasedFolder: URL { vault.rootURL.appendingPathComponent(ErasedCopyNames.folder, isDirectory: true) }

    /// A symbolic link in `.note62` or in the folder of the backups would send what is written, or removed, somewhere
    /// else.
    private func refuseSymbolicLinksOnErasedPath() throws {
        for component in [".note62", ErasedCopyNames.folder] {
            let link = vault.rootURL.appendingPathComponent(component, isDirectory: true)
            let type = try? FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType
            if type == .typeSymbolicLink { throw VaultError.symbolicLink(component) }
        }
    }

    public func keepErasedCopy(_ data: Data, of path: String, at date: Date) async throws {
        let manager = FileManager.default
        try refuseSymbolicLinksOnErasedPath()
        do { try manager.createDirectory(at: erasedFolder, withIntermediateDirectories: true) } catch {
            throw VaultError.io(path: ErasedCopyNames.folder, message: error.localizedDescription)
        }
        for counter in 0..<1000 {
            let url = erasedFolder.appendingPathComponent(
                ErasedCopyNames.fileName(for: path, at: date, counter: counter))
            guard !manager.fileExists(atPath: url.path) else { continue }
            do {
                try data.write(to: url, options: .atomic)
                // The written copy is read back: a failed backup must not let the original go.
                guard (try? Data(contentsOf: url)) == data else {
                    throw VaultError.io(path: path, message: "the backup could not be verified")
                }
            } catch let error as VaultError {
                throw error
            } catch {
                throw VaultError.io(path: path, message: error.localizedDescription)
            }
            return
        }
        throw VaultError.io(path: path, message: "no free backup name")
    }

    public func removeErasedCopies(olderThan cutoff: Date) async throws {
        try refuseSymbolicLinksOnErasedPath()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: erasedFolder.path)) ?? []
        for name in names {
            guard let made = ErasedCopyNames.date(of: name), made < cutoff else { continue }
            try? FileManager.default.removeItem(at: erasedFolder.appendingPathComponent(name))
        }
    }
}

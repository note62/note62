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
    /// Refuses new writes of the app to `path` and waits for those already running, like the locking of a note
    /// does: what is read afterwards is final until ``releaseWriters(_:)``. Called before a readable file is
    /// read and erased because of a lock of another device. The default does nothing.
    func holdWriters(_ path: String) async
    /// Ends ``holdWriters(_:)``.
    func releaseWriters(_ path: String) async
    /// Keeps `data` (the content of `path`, already encrypted) in a local backup that is neither synchronized nor
    /// indexed, with the time it was made. Called before ``erase(_:)``: a file is not removed for good unless this
    /// succeeded. The default throws, so a store without a backup never erases.
    func keepErasedCopy(_ data: Data, of path: String, at date: Date) async throws
    /// Removes the backups made before `cutoff`.
    func removeErasedCopies(olderThan cutoff: Date) async throws
    /// Removes from the vault trash the readable copies of `path` (a note that was locked on another device: the
    /// trash keeps files readable). Returns how many were removed. The default has no trash.
    func forgetTrashed(_ path: String) async throws -> Int
    /// Whether the vault trash holds a readable copy of `path` (what ``forgetTrashed(_:)`` would remove). The default
    /// is `false`.
    func hasTrashed(_ path: String) async -> Bool
    /// The files the app wrote into a new vault itself, with the hash of what it wrote (local state, never
    /// synchronized). The first run against a server that already holds files removes the untouched ones instead of
    /// uploading them. The default has none.
    func starterFiles() async -> [StarterFile]
    /// Drops the record of ``starterFiles()``: the files are notes from now on.
    func forgetStarterFiles() async
    /// The files as ``scan()`` gives them and every folder below the root that the store does not leave out, from
    /// the same walk. `folders` is `nil` for a store that does not know folders: the engine then leaves them alone.
    func scanWithFolders() async throws -> (files: [LocalFileInfo], folders: [String]?)
    /// Whether `path` is a folder now (a file, a link or nothing is not).
    func folderExists(_ path: String) async throws -> Bool
    /// Creates the folder and the missing ones above it; one that exists is fine.
    func createFolder(_ path: String) async throws
    /// Removes the folder only when nothing is in it but Finder's litter (`.DS_Store`, `._*`). Returns `false`, with
    /// the folder left as it is, when it holds a file or a folder; a missing folder is `true`.
    func removeEmptyFolder(_ path: String) async throws -> Bool
    /// ``isIgnored(_:)`` for a folder (a rule such as `build/` matches folders only).
    func isIgnoredFolder(_ path: String) -> Bool
}

/// A store that cannot keep the backup of an erased file.
public struct NoErasedCopyStore: Error, Equatable, Sendable {}

extension SyncLocalStore {
    public func isIgnored(_ path: String) -> Bool { false }
    public func erase(_ path: String) async throws { try await trash(path) }
    public func holdWriters(_ path: String) async {}
    public func releaseWriters(_ path: String) async {}
    public func keepErasedCopy(_ data: Data, of path: String, at date: Date) async throws { throw NoErasedCopyStore() }
    public func removeErasedCopies(olderThan cutoff: Date) async throws {}
    public func forgetTrashed(_ path: String) async throws -> Int { 0 }
    public func hasTrashed(_ path: String) async -> Bool { false }
    public func starterFiles() async -> [StarterFile] { [] }
    public func forgetStarterFiles() async {}
    public func scanWithFolders() async throws -> (files: [LocalFileInfo], folders: [String]?) {
        (try await scan(), nil)
    }
    public func folderExists(_ path: String) async throws -> Bool { false }
    public func createFolder(_ path: String) async throws { throw VaultError.invalidPath(path) }
    public func removeEmptyFolder(_ path: String) async throws -> Bool { false }
    public func isIgnoredFolder(_ path: String) -> Bool { isIgnored(path) }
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
/// hides from its own API.
enum LockJournalPaths {
    static let folder = ".note62/lock-journal/"

    /// `.note62/lock-journal/<name>.json` and `.note62/lock-journal/acks/<name>.json`, plain names only.
    static func isJournalFile(_ path: String) -> Bool {
        guard path.hasPrefix(folder) else { return false }
        var rest = Substring(path.dropFirst(folder.count))
        if rest.hasPrefix("acks/") { rest = rest.dropFirst(5) }
        return isPlainJSONName(rest)
    }

    static func isAck(_ path: String) -> Bool { path.hasPrefix(folder + "acks/") }

    /// `<name>.json` with ASCII letters, digits, `-`, `_` and `.`, not starting with a dot.
    static func isPlainJSONName(_ name: Substring) -> Bool {
        name.hasSuffix(".json") && name.count > 5 && !name.hasPrefix(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) }
    }
}

/// The files of `.note62/` that a store may hand to the engine, and only when lock support is switched on: the
/// journal and the lock state (`locked.json`, `lock-keys/<name>.json`, `locked-folders/<name>.json`, docs/16).
/// Nothing else of `.note62/` is ever synchronized.
enum LockStatePaths {
    static let index = ".note62/locked.json"
    static let keysFolder = ".note62/lock-keys/"
    static let foldersFolder = ".note62/locked-folders/"

    /// The folders that hold synchronized files (with a trailing slash).
    static let folders = [LockJournalPaths.folder, LockJournalPaths.folder + "acks/", keysFolder, foldersFolder]

    /// A file of the lock state that is not a journal file: the first step of a synchronization (the keys must be
    /// here before a transition is applied).
    static func isStateFile(_ path: String) -> Bool {
        path == index || isKeyFile(path) || isFolderMarker(path)
    }

    /// `.note62/lock-keys/<name>.json`: a pair of keys. Never deleted by a synchronization, retired pairs stay.
    static func isKeyFile(_ path: String) -> Bool { isFile(path, in: keysFolder) }

    static func isFolderMarker(_ path: String) -> Bool { isFile(path, in: foldersFolder) }

    /// Everything the engine synchronizes of `.note62/`.
    static func isSynced(_ path: String) -> Bool { LockJournalPaths.isJournalFile(path) || isStateFile(path) }

    private static func isFile(_ path: String, in folder: String) -> Bool {
        path.hasPrefix(folder) && LockJournalPaths.isPlainJSONName(path.dropFirst(folder.count))
    }
}

/// ``SyncLocalStore`` over a ``Vault``: scanning, moves and the trash are the vault's, bytes are written atomically
/// (temporary file and rename, `Data.write(options: .atomic)`).
///
/// The check of `expectedHash` and the replacement are not one atomic step against other processes; the window is
/// a few milliseconds and the replaced content is kept in the history by the engine before the write.
public struct VaultLocalStore: SyncLocalStore {
    private let vault: Vault
    private let syncsLockJournal: Bool

    /// - Parameter syncsLockJournal: also hands the lock state and the lock journal (`LockStatePaths`) to the
    ///   engine (the engine then takes the keys first and processes the records of the other devices before it
    ///   compares paths).
    public init(vault: Vault, syncsLockJournal: Bool = false) {
        self.vault = vault
        self.syncsLockJournal = syncsLockJournal
    }

    private func isJournal(_ path: String) -> Bool {
        syncsLockJournal && LockStatePaths.isSynced(path)
    }

    /// A file of `.note62/` that the store reads and writes itself, because the vault hides that folder: the lock
    /// state and journal (with lock support) and the CSS snippets.
    private func isMetadata(_ path: String) -> Bool {
        isJournal(path) || SnippetPaths.isSnippet(path)
    }

    /// The URL of a journal file, or `nil` when the journal folder (or a parent) is a symbolic link.
    private func journalURL(_ path: String) throws -> URL {
        guard LockStatePaths.isSynced(path) || SnippetPaths.isSnippet(path) else { throw VaultError.invalidPath(path) }
        var url = vault.rootURL
        for component in path.split(separator: "/").dropLast() {
            url.appendPathComponent(String(component), isDirectory: true)
            let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            if type == .typeSymbolicLink { throw VaultError.symbolicLink(path) }
        }
        let file = url.appendingPathComponent(VaultPath.name(of: path))
        // A snippet that is a link could carry a file from outside the vault (the app skips it, too).
        let fileType = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.type] as? FileAttributeType
        if SnippetPaths.isSnippet(path), fileType == .typeSymbolicLink { throw VaultError.symbolicLink(path) }
        return file
    }

    /// The journal files, and the journal folders that exist but could not be listed. A folder that is not there
    /// has no files; one that cannot be read must not look empty, or the engine would take its records for deleted
    /// and delete them on the server.
    private func journalFiles() -> (files: [LocalFileInfo], unreadable: [String]) {
        guard syncsLockJournal else { return ([], []) }
        var files: [LocalFileInfo] = []
        var unreadable: [String] = []
        if let info = journalInfo(LockStatePaths.index) { files.append(info) }
        for relative in LockStatePaths.folders {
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
            for name in names.sorted() where LockStatePaths.isSynced(relative + name) {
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

    /// A snippet as the scan lists it: a link is "too large" (see ``snippetFiles()``), a missing file is `nil`.
    private func snippetInfo(_ path: String) -> LocalFileInfo? {
        guard (try? journalURL(path)) != nil else { return LocalFileInfo(path: path, size: Int64.max, modified: 0) }
        return journalInfo(path)
    }

    public func scan() async throws -> [LocalFileInfo] { try await scanWithFolders().files }

    public func scanWithFolders() async throws -> (files: [LocalFileInfo], folders: [String]?) {
        let tree = try vault.scan()
        // A folder or file the walk could not read is missing from the result, not deleted: a scan that is not
        // complete must not reach the engine, or it would delete the unreadable files on the server.
        let files = tree.files.map {
            LocalFileInfo(path: $0.path, size: $0.size, modified: $0.modified?.timeIntervalSince1970 ?? 0)
        }
        let journal = journalFiles()
        let snippets = SnippetPaths.scan(in: vault.rootURL, ignoring: isIgnoredByRules)
        let complete = try Self.requireComplete(
            files + journal.files + snippets.files,
            unreadable: tree.issues.filter { $0.kind == .unreadable }.map(\.path) + journal.unreadable
                + snippets.unreadable)
        return (complete, Self.folders(below: tree.root))
    }

    /// Every folder below `node` (not the root itself).
    static func folders(below node: VaultNode?) -> [String] {
        guard let node else { return [] }
        var result: [String] = []
        for child in node.children where child.kind == .directory {
            result.append(child.path)
            result += folders(below: child)
        }
        return result
    }

    /// Spelled exactly so: on a case-insensitive volume, `old` after a rename of `Old` is not `Old` any more.
    public func folderExists(_ path: String) async throws -> Bool {
        guard let url = try? vault.url(for: path), Self.type(of: url) == .typeDirectory else { return false }
        var parent = vault.rootURL
        for name in VaultPath.components(path) {
            // `String ==` compares canonically (NFC and NFD alike) but with case.
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path), names.contains(name)
            else { return false }
            parent.appendPathComponent(name)
        }
        return true
    }

    public func createFolder(_ path: String) async throws { try vault.createDirectory(at: path) }

    public func removeEmptyFolder(_ path: String) async throws -> Bool {
        let url = try vault.url(for: path)
        let type = Self.type(of: url)
        guard type != nil else { return true }
        guard type == .typeDirectory, let names = try? FileManager.default.contentsOfDirectory(atPath: url.path)
        else { return false }
        // A subfolder is content too (the other side may have just made it): only Finder's litter may go with it.
        guard names.allSatisfy(Self.isFinderJunk) else { return false }
        for name in names {
            let item = url.appendingPathComponent(name)
            guard Self.type(of: item) == .typeRegular else { return false }
            unlink(item.path)
        }
        // `rmdir` refuses a folder that is not empty: a file saved there meanwhile stays, and so does the folder.
        return rmdir(url.path) == 0
    }

    public func isIgnoredFolder(_ path: String) -> Bool { vault.isExcluded(path, isDirectory: true) }

    /// The kind of the item itself (a symbolic link is a link, never what it points to); `nil` when nothing is there.
    private static func type(of url: URL) -> FileAttributeType? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType
    }

    /// The files of a scan, or ``LocalScanError/incomplete(unreadable:)`` when the scan could not read everything.
    static func requireComplete(_ files: [LocalFileInfo], unreadable: [String]) throws -> [LocalFileInfo] {
        if !unreadable.isEmpty { throw LocalScanError.incomplete(unreadable: unreadable.sorted()) }
        return files
    }

    public func stat(_ path: String) async throws -> LocalFileInfo? {
        if SnippetPaths.isSnippet(path) { return snippetInfo(path) }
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
        let url = isMetadata(path) ? try journalURL(path) : try vault.url(for: path)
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
        let url = isMetadata(path) ? try journalURL(path) : try vault.url(for: path)
        var exists = FileManager.default.fileExists(atPath: url.path)
        if exists && expectedHash == nil && !isMetadata(path) && Self.removeFolderWithoutFiles(at: url) {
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
            if isMetadata(path) {
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            } else if !parent.isEmpty {
                try vault.createDirectory(at: parent)
            }
        }
        do {
            // A file that is being protected (or locked) is not replaced by a download meanwhile: the write is
            // refused and the synchronization tries again later.
            if isMetadata(path) {
                try data.write(to: url, options: .atomic)
            } else {
                try vault.lockGate.write(to: path) {
                    // Protected here meanwhile (the transition already ended): the readable file must not come
                    // back beside its encrypted twin. The device that changed it keeps its edit encrypted when it
                    // applies this device's lock record; until then the download is refused and tried again.
                    if hasProtectedTwin(path) { throw VaultError.noteBeingLocked(path) }
                    try data.write(to: url, options: .atomic)
                }
            }
        } catch let error as VaultError {
            throw error
        } catch {
            throw VaultError.io(path: path, message: error.localizedDescription)
        }
        return true
    }

    public func move(from source: String, to destination: String) async throws {
        if SnippetPaths.isSnippet(source), SnippetPaths.isSnippet(destination) {
            return try SnippetPaths.renameFile(
                from: journalURL(source), to: journalURL(destination), source, destination)
        }
        guard !isMetadata(source), !isMetadata(destination) else { throw VaultError.invalidPath(source) }
        try vault.move(from: source, to: destination)
    }

    public func trash(_ path: String) async throws {
        // A journal record that was deleted elsewhere (pruned) is just removed: it is metadata, not content.
        if isMetadata(path) { return try await erase(path) }
        try vault.moveToTrash(path)
    }

    public func starterFiles() async -> [StarterFile] { vault.starterFiles() }

    public func forgetStarterFiles() async { vault.forgetStarterFiles() }

    public func hasTrashed(_ path: String) async -> Bool {
        let items = (try? VaultTrash(vault: vault).items()) ?? []
        return items.contains { $0.isFile && $0.isCopy(of: path) }
    }

    public func forgetTrashed(_ path: String) async throws -> Int {
        let trash = VaultTrash(vault: vault)
        var removed = 0
        for item in try trash.items()
        where item.isFile && item.isCopy(of: path) {
            if try trash.deletePermanently(item) { removed += 1 }
        }
        return removed
    }

    public func erase(_ path: String) async throws {
        let url = isMetadata(path) ? try journalURL(path) : try vault.url(for: path)
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            if !FileManager.default.fileExists(atPath: url.path) { throw VaultError.notFound(path) }
            throw VaultError.io(path: path, message: error.localizedDescription)
        }
    }

    /// Whether `path` (a readable file) has its encrypted twin `path.n62lock` in the vault.
    private func hasProtectedTwin(_ path: String) -> Bool {
        guard !path.hasSuffix("." + LockedFile.pathExtension),
            let twin = try? vault.url(for: path + "." + LockedFile.pathExtension)
        else { return false }
        return FileManager.default.fileExists(atPath: twin.path)
    }

    public func holdWriters(_ path: String) async {
        let gate = vault.lockGate
        gate.begin([path])
        await Task.detached { gate.waitForWriters(of: [path]) }.value
    }

    public func releaseWriters(_ path: String) async { vault.lockGate.end([path]) }

    public func isIgnored(_ path: String) -> Bool {
        // The metadata files are exempt from the exclusion of `.note62/` itself, not from the rules of the user.
        if SnippetPaths.isSnippet(path) { return isIgnoredByRules(path) }
        if isMetadata(path) { return false }
        return vault.isExcluded(path, isDirectory: false)
    }

    private func isIgnoredByRules(_ path: String) -> Bool {
        vault.ignoreRules.isIgnoredWithAncestors(path, isDirectory: false)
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

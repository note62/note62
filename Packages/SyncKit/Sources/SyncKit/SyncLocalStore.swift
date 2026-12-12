import Foundation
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
}

extension SyncLocalStore {
    public func isIgnored(_ path: String) -> Bool { false }
    public func erase(_ path: String) async throws { try await trash(path) }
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
            if let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType,
                type == .typeSymbolicLink
            {
                throw VaultError.symbolicLink(path)
            }
        }
        return url.appendingPathComponent(VaultPath.name(of: path))
    }

    private func journalFiles() -> [LocalFileInfo] {
        guard syncsLockJournal else { return [] }
        var result: [LocalFileInfo] = []
        for folder in ["", "acks/"] {
            let relative = LockJournalPaths.folder + folder
            guard let url = try? journalURL(relative + "x.json").deletingLastPathComponent(),
                let names = try? FileManager.default.contentsOfDirectory(atPath: url.path)
            else { continue }
            for name in names.sorted() where LockJournalPaths.isJournalFile(relative + name) {
                if let info = journalInfo(relative + name) { result.append(info) }
            }
        }
        return result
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
        return try Self.requireComplete(
            files + journalFiles(), unreadable: tree.issues.filter { $0.kind == .unreadable }.map(\.path))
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

    public func write(_ data: Data, to path: String, expectedHash: String?) async throws -> Bool {
        let url = isJournal(path) ? try journalURL(path) : try vault.url(for: path)
        let exists = FileManager.default.fileExists(atPath: url.path)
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
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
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
}

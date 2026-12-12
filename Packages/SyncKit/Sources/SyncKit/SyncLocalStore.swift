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
}

extension SyncLocalStore {
    public func isIgnored(_ path: String) -> Bool { false }
}

/// ``SyncLocalStore`` over a ``Vault``: scanning, moves and the trash are the vault's, bytes are written atomically
/// (temporary file and rename, `Data.write(options: .atomic)`).
///
/// The check of `expectedHash` and the replacement are not one atomic step against other processes; the window is
/// a few milliseconds and the replaced content is kept in the history by the engine before the write.
public struct VaultLocalStore: SyncLocalStore {
    private let vault: Vault

    public init(vault: Vault) {
        self.vault = vault
    }

    public func scan() async throws -> [LocalFileInfo] {
        let tree = try vault.scan()
        // A folder or file the walk could not read is missing from the result, not deleted: a scan that is not
        // complete must not reach the engine, or it would delete the unreadable files on the server.
        let files = tree.files.map {
            LocalFileInfo(path: $0.path, size: $0.size, modified: $0.modified?.timeIntervalSince1970 ?? 0)
        }
        return try Self.requireComplete(files, unreadable: tree.issues.filter { $0.kind == .unreadable }.map(\.path))
    }

    /// The files of a scan, or ``LocalScanError/incomplete(unreadable:)`` when the scan could not read everything.
    static func requireComplete(_ files: [LocalFileInfo], unreadable: [String]) throws -> [LocalFileInfo] {
        if !unreadable.isEmpty { throw LocalScanError.incomplete(unreadable: unreadable.sorted()) }
        return files
    }

    public func stat(_ path: String) async throws -> LocalFileInfo? {
        let url = try vault.url(for: path)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
            attributes[.type] as? FileAttributeType == .typeRegular
        else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return LocalFileInfo(path: path, size: size, modified: modified)
    }

    public func read(_ path: String) async throws -> Data {
        let url = try vault.url(for: path)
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
        let url = try vault.url(for: path)
        var exists = FileManager.default.fileExists(atPath: url.path)
        if exists && expectedHash == nil && Self.removeFolderWithoutFiles(at: url) { exists = false }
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
            if !parent.isEmpty { try vault.createDirectory(at: parent) }
        }
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw VaultError.io(path: path, message: error.localizedDescription)
        }
        return true
    }

    public func move(from source: String, to destination: String) async throws {
        try vault.move(from: source, to: destination)
    }

    public func trash(_ path: String) async throws {
        try vault.moveToTrash(path)
    }

    public func isIgnored(_ path: String) -> Bool {
        vault.isExcluded(path, isDirectory: false)
    }
}

import Foundation
import VaultKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A file in the trash of the vault.
public struct TrashItem: Sendable, Equatable {
    /// Path under the vault root, starting with `.trash/`.
    public var trashPath: String
    /// Where the file was before it was trashed (`.trash/Notes/a.md` came from `Notes/a.md`; a numeric suffix added
    /// because of a name collision, `a 2.md`, stays in the name).
    public var originalPath: String
    public var size: Int64
    /// When the file got into the trash. For a file that lay in a folder which was trashed as a whole, and for a file
    /// in a subfolder of the trash, it is the latest change of the file or of the folders above it in the trash, so
    /// it may be later than the real time (never earlier): a trashed folder is not emptied at once because its
    /// notes are old.
    public var trashedAt: Date
}

/// The vault trash `.trash/` (`docs/06-sync.md`): what synchronization removes locally ends here (and in the
/// history), and what lies there longer than `retentionDays` (30) is emptied. The trash is local and is not
/// synchronized, because VaultKit ignores `.trash/` on purpose.
///
/// VaultKit moves files into the trash (`Vault.moveToTrash`) and back (`Vault.restoreFromTrash`, one atomic rename
/// that never replaces); this type lists, restores one file under a free name, and deletes.
public struct VaultTrash: Sendable {
    private let vault: Vault
    public let retentionDays: Int

    public init(vault: Vault, retentionDays: Int = 30) {
        self.vault = vault
        self.retentionDays = retentionDays
    }

    private var trashURL: URL { vault.rootURL.appendingPathComponent(Vault.trashFolderName, isDirectory: true) }

    /// All files in the trash, newest first.
    public func items() throws -> [TrashItem] {
        guard FileManager.default.fileExists(atPath: trashURL.path) else { return [] }
        let enumerator = FileManager.default.enumerator(atPath: trashURL.path)
        var result: [TrashItem] = []
        var folderChanges: [String: Date?] = [:]
        while let relative = enumerator?.nextObject() as? String {
            let url = trashURL.appendingPathComponent(relative)
            guard let info = Self.status(of: url), info.isFile else { continue }
            // Moving a folder changes the folder, not the files in it.
            var folders: [Date] = []
            var folder = VaultPath.parent(of: relative)
            while !folder.isEmpty {
                if folderChanges[folder] == nil {
                    folderChanges[folder] = .some(Self.status(of: trashURL.appendingPathComponent(folder))?.changed)
                }
                if let change = folderChanges[folder] ?? nil { folders.append(change) }
                folder = VaultPath.parent(of: folder)
            }
            result.append(
                TrashItem(
                    trashPath: Vault.trashFolderName + "/" + relative, originalPath: relative, size: info.size,
                    trashedAt: Self.trashedAt(file: info.changed, folders: folders)))
        }
        return result.sorted { $0.trashedAt > $1.trashedAt }
    }

    /// The time a file is counted as trashed: the latest of the change of the file and of the folders above it.
    static func trashedAt(file: Date, folders: [Date]) -> Date {
        folders.reduce(file) { max($0, $1) }
    }

    /// Moves the file back. When something is at the original path now, the file comes back as
    /// `name (obnoveno).ext` (numbered if needed); nothing is overwritten. Returns the path it has now.
    @discardableResult
    public func restore(_ item: TrashItem) throws -> String {
        let source = trashURL.appendingPathComponent(String(item.trashPath.dropFirst(Vault.trashFolderName.count + 1)))
        guard Self.status(of: source)?.isFile == true else { throw VaultError.notFound(item.trashPath) }
        let parts = item.originalPath.split(separator: "/").map(String.init)
        guard !parts.isEmpty, !parts.contains(".."), !parts.contains("."), parts[0] != Vault.metadataFolderName else {
            throw VaultError.invalidPath(item.originalPath)
        }
        for counter in 0..<1000 {
            let path = counter == 0 ? item.originalPath : Self.numbered(item.originalPath, counter)
            do {
                // One atomic rename: when the name is taken (also a moment ago) it fails and nothing is replaced.
                try vault.restoreFromTrash(item.trashPath, to: path)
                return path
            } catch VaultError.alreadyExists {
                continue
            }
        }
        throw VaultError.noFreeName(item.originalPath)
    }

    /// Deletes one file for good (the "Smazat natrvalo" action).
    public func deletePermanently(_ item: TrashItem) throws {
        let source = trashURL.appendingPathComponent(String(item.trashPath.dropFirst(Vault.trashFolderName.count + 1)))
        guard Self.status(of: source)?.isFile == true else { return }
        try FileManager.default.removeItem(at: source)
    }

    /// Deletes what has been in the trash for more than `retentionDays`. Returns the number of files. Empty folders
    /// left behind are removed too. A file that cannot be deleted does not stop the others; the first failure is
    /// thrown at the end.
    @discardableResult
    public func emptyExpired(now: Date = Date()) throws -> Int {
        let limit = now.addingTimeInterval(-Double(retentionDays) * 86400)
        return try delete(try items().filter { $0.trashedAt < limit })
    }

    /// Deletes everything in the trash (the "Vysypat koš" action). Returns the number of files.
    @discardableResult
    public func emptyAll() throws -> Int {
        try delete(try items())
    }

    private func delete(_ doomed: [TrashItem]) throws -> Int {
        var removed = 0
        var failure: Error?
        for item in doomed {
            do {
                try deletePermanently(item)
                removed += 1
            } catch {
                failure = failure ?? error
            }
        }
        removeEmptyFolders()
        if let failure { throw failure }
        return removed
    }

    private func removeEmptyFolders() {
        guard let enumerator = FileManager.default.enumerator(atPath: trashURL.path) else { return }
        var folders: [String] = []
        while let relative = enumerator.nextObject() as? String {
            if Self.status(of: trashURL.appendingPathComponent(relative))?.isFile == false { folders.append(relative) }
        }
        for relative in folders.sorted(by: { $0.count > $1.count }) {  // deepest first
            let url = trashURL.appendingPathComponent(relative)
            if ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? ["x"]).isEmpty {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    private static func numbered(_ path: String, _ counter: Int) -> String {
        let directory = path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
        let name = String(path.dropFirst(directory.count))
        let label = counter == 1 ? " (obnoveno)" : " (obnoveno \(counter))"
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return directory + name + label }
        return directory + String(name[..<dot]) + label + String(name[dot...])
    }

    /// File type, size and the time of the last change of the inode. A rename changes it, so it is the moment the
    /// file got into the trash (the modification time stays that of the note).
    private struct FileStatus {
        var isFile: Bool
        var size: Int64
        var changed: Date
    }

    private static func status(of url: URL) -> FileStatus? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        #if canImport(Darwin)
        let seconds = Double(info.st_ctimespec.tv_sec) + Double(info.st_ctimespec.tv_nsec) / 1e9
        #else
        let seconds = Double(info.st_ctim.tv_sec) + Double(info.st_ctim.tv_nsec) / 1e9
        #endif
        return FileStatus(
            isFile: info.st_mode & S_IFMT == S_IFREG, size: Int64(info.st_size),
            changed: Date(timeIntervalSince1970: seconds))
    }
}

import Foundation
import MCPKit
import SyncKit
import VaultKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// What an agent may see of a vault: the vault without what the owner and the client excluded, without the metadata
/// of the server and the vault, the trash, protected folders and locked notes. One place decides it for the working
/// copy that is made at the start and for the paths that are applied back to the vault.
struct ACPViewPolicy: Sendable {
    let vault: Vault
    private let excluded: [String]
    private let protectedFolders: ProtectedFolders

    /// - Parameters:
    ///   - serverExclusions: the exclusions of the vault in the configuration.
    ///   - clientExclusions: the folders the client asked to leave out (`configure`), already checked for form.
    /// - Throws: when the protected folders of the vault cannot be read (no agent is given a vault it cannot judge).
    init(vault: Vault, serverExclusions: [String], clientExclusions: [String]) throws {
        self.vault = vault
        excluded = (serverExclusions + clientExclusions).map {
            NoteAccess.key(VaultPath.components($0).joined(separator: "/"))
        }.filter { !$0.isEmpty }
        protectedFolders = try ProtectedFolders(vault: vault)
    }

    func isHidden(_ path: String, isDirectory: Bool) -> Bool {
        let parts = VaultPath.components(path)
        guard let first = parts.first.map(VaultPath.folded) else { return true }
        if first == DAVStore.reservedName.lowercased() || first == Vault.trashFolderName { return true }
        if parts.contains(where: { $0.hasPrefix(DAVStore.temporaryPrefix) }) { return true }
        if vault.isExcluded(path, isDirectory: isDirectory) { return true }
        let key = NoteAccess.key(path)
        if excluded.contains(where: { VaultPath.isDescendant(key, of: $0) }) { return true }
        return protectedFolders.contains(path)
    }
}

enum ACPSnapshotError: Error, CustomStringConvertible {
    case tooLarge(String)
    case unreadable

    var description: String {
        switch self {
        case .tooLarge(let what): "the vault is too large for an agent session (\(what))"
        case .unreadable: "the vault could not be copied"
        }
    }
}

/// What the copy had when the agent got it (or when a change was last applied): the digest of the content the vault
/// had, and the size and time of change of the copy, so the next look can tell what the agent touched.
struct ACPBaseEntry: Sendable, Equatable {
    var hash: String
    var size: Int
    var modified: Date
}

/// A file of the copy as it is now.
struct ACPCopyFile: Sendable, Equatable {
    var size: Int
    var modified: Date
}

/// The working copy of one session (docs/13, "Vzdálení ACP agenti"): the files of the vault the agent may see, copied
/// into a folder of their own where the agent runs. This is the file system view of the agent: what is not copied does
/// not exist for it. Nothing the agent does in the copy reaches the vault except through ``ACPWriteBack``.
///
/// The copy is made once, at the start, and is not refreshed: it shows the vault as it was then. Files are copied,
/// never linked, so the agent cannot write through to the original. Symbolic links of the vault are not followed or
/// copied, and links the agent makes in the copy are never read when changes are applied.
final class ACPWorkingCopy: @unchecked Sendable {
    /// The folder of the session: `workspace` is where the agent runs, `temporary` is its `TMPDIR`.
    let directory: URL
    let workspace: URL
    let temporary: URL
    let policy: ACPViewPolicy
    private let lock = NSLock()
    private var entries: [String: ACPBaseEntry] = [:]
    /// The paths whose last change could not be applied because the vault changed meanwhile.
    private var conflicted: Set<String> = []
    private(set) var skipped = 0

    static let folderPrefix = "note62d-acp-"

    /// Copies the visible files of the vault. Throws ``ACPSnapshotError`` when they exceed the limits.
    init(policy: ACPViewPolicy, limits: ACPConfiguration, workDirectory: URL) throws {
        self.policy = policy
        let fileManager = FileManager.default
        directory = workDirectory.appendingPathComponent(
            Self.folderPrefix + "\(getpid())-" + UUID().uuidString, isDirectory: true)
        workspace = directory.appendingPathComponent("workspace", isDirectory: true)
        temporary = directory.appendingPathComponent("tmp", isDirectory: true)
        try fileManager.createDirectory(
            at: workDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try fileManager.createDirectory(
                at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try fileManager.createDirectory(
                at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var totals = (files: 0, bytes: 0)
            try copy(from: policy.vault.rootURL, path: "", limits: limits, totals: &totals)
        } catch {
            remove()
            throw error
        }
    }

    deinit { remove() }

    /// Removes the copy (everything of the session).
    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Removes the folders of sessions of processes that are gone (a crash or a kill leaves them behind).
    static func removeStale(in workDirectory: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: workDirectory.path)) ?? []
        for name in names where name.hasPrefix(folderPrefix) {
            let rest = name.dropFirst(folderPrefix.count)
            guard let owner = rest.split(separator: "-").first.flatMap({ pid_t($0) }) else { continue }
            if owner != getpid(), kill(owner, 0) != 0, errno == ESRCH {
                try? FileManager.default.removeItem(at: workDirectory.appendingPathComponent(name))
            }
        }
    }

    // MARK: Making the copy

    private func copy(
        from folder: URL, path: String, limits: ACPConfiguration, totals: inout (files: Int, bytes: Int)
    ) throws {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            throw ACPSnapshotError.unreadable
        }
        let keys = Set(names.map(NoteAccess.key))
        for name in names.sorted() {
            let child = VaultPath.join(path, name)
            let url = folder.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                if policy.isHidden(child, isDirectory: true) { continue }
                try FileManager.default.createDirectory(
                    at: workspace.appendingPathComponent(child), withIntermediateDirectories: false,
                    attributes: [.posixPermissions: 0o700])
                try copy(from: url, path: child, limits: limits, totals: &totals)
            case S_IFREG:
                if Self.isLocked(name) || policy.isHidden(child, isDirectory: false) { continue }
                // A note next to its locked twin is a leftover of the plain text, not something to show.
                if name.lowercased().hasSuffix(".md"), keys.contains(NoteAccess.key(name + Vault.lockedSuffix)) {
                    continue
                }
                guard Int(info.st_size) <= limits.maxFileBytes else {
                    skipped += 1
                    continue
                }
                totals.files += 1
                totals.bytes += Int(info.st_size)
                guard totals.files <= limits.maxSnapshotFiles else { throw ACPSnapshotError.tooLarge("files") }
                guard totals.bytes <= limits.maxSnapshotBytes else { throw ACPSnapshotError.tooLarge("bytes") }
                try copyFile(url, to: child)
            default:
                continue  // links and special files are never followed
            }
        }
    }

    private func copyFile(_ source: URL, to path: String) throws {
        guard let data = Self.contents(of: source, limit: Int.max), !Self.looksLocked(data) else { return }
        let target = workspace.appendingPathComponent(path)
        guard
            FileManager.default.createFile(atPath: target.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw ACPSnapshotError.unreadable }
        guard let file = Self.fileInfo(target) else { throw ACPSnapshotError.unreadable }
        lock.withLock {
            entries[path] = ACPBaseEntry(hash: ContentHash.sha256Hex(data), size: file.size, modified: file.modified)
        }
    }

    // MARK: Looking at the copy

    /// A locked note or attachment: it is on the server only as ciphertext and is never shown to an agent.
    static func isLocked(_ name: String) -> Bool { name.lowercased().hasSuffix(Vault.lockedSuffix) }

    /// The payload of a locked file starts with `N62LOCK` (after an optional byte order mark).
    static func looksLocked(_ data: Data) -> Bool {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let head = data.starts(with: bom) ? data.dropFirst(bom.count) : data[...]
        return head.starts(with: Data("N62LOCK".utf8))
    }

    /// The content of a regular file (not a link, not a special file), nil when it is none, cannot be read or is
    /// longer than `limit`.
    static func contents(of url: URL, limit: Int) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, Int(info.st_size) <= limit else {
            return nil
        }
        return try? handle.readToEnd() ?? Data()
    }

    static func fileInfo(_ url: URL) -> ACPCopyFile? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        let modified = (attributes?[.modificationDate] as? Date) ?? .distantPast
        return ACPCopyFile(size: Int(info.st_size), modified: modified)
    }

    /// The regular files of the copy now, by their path in the vault. Links are not followed and not listed; neither
    /// is anything inside a folder that is a link.
    func scan() -> [String: ACPCopyFile] {
        var found: [String: ACPCopyFile] = [:]
        func visit(_ folder: URL, _ path: String) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
            for name in names {
                let child = VaultPath.join(path, name)
                let url = folder.appendingPathComponent(name)
                var info = stat()
                guard lstat(url.path, &info) == 0 else { continue }
                switch info.st_mode & S_IFMT {
                case S_IFDIR: visit(url, child)
                case S_IFREG: if let file = Self.fileInfo(url) { found[child] = file }
                default: continue
                }
            }
        }
        visit(workspace, "")
        return found
    }

    func url(of path: String) -> URL { workspace.appendingPathComponent(path) }

    // MARK: State of the paths

    func base(of path: String) -> ACPBaseEntry? { lock.withLock { entries[path] } }
    var basePaths: [String] { lock.withLock { Array(entries.keys) } }

    func setBase(_ path: String, hash: String, of file: ACPCopyFile) {
        lock.withLock { entries[path] = ACPBaseEntry(hash: hash, size: file.size, modified: file.modified) }
    }

    func dropBase(_ path: String) { lock.withLock { entries[path] = nil } }

    func markConflict(_ path: String) { lock.withLock { _ = conflicted.insert(path) } }
    func clearConflict(_ path: String) { lock.withLock { _ = conflicted.remove(path) } }
    var conflicts: [String] { lock.withLock { conflicted.sorted() } }
}

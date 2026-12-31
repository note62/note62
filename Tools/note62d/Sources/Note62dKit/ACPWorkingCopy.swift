import Foundation
import MCPKit
import SyncKit
import VaultKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// What an agent may see of a vault: the vault without what the owner excluded in the configuration, without the metadata
/// of the server and the vault, the trash, protected folders, journals closed to agents and locked notes. One place decides it for the working
/// copy that is made at the start and for the paths that are applied back to the vault.
struct ACPViewPolicy: Sendable {
    let vault: Vault
    private let excluded: [String]
    private let protectedFolders: ProtectedFolders
    private let journals: JournalAgentAccess

    /// - Parameters:
    ///   - serverExclusions: the exclusions of the vault in the configuration.
    /// - Throws: when the protected folders or the journals of the vault cannot be read (no agent is given a vault it cannot judge).
    init(vault: Vault, serverExclusions: [String]) throws {
        self.vault = vault
        excluded = serverExclusions.map {
            NoteAccess.key(VaultPath.components($0).joined(separator: "/"))
        }.filter { !$0.isEmpty }
        protectedFolders = try ProtectedFolders(vault: vault)
        journals = JournalAgentAccess(vault: vault)
        if journals.closed().isWholeVault { throw ToolError(JournalAgentAccess.unreadableMessage) }
    }

    func isHidden(_ path: String, isDirectory: Bool) -> Bool {
        let parts = VaultPath.components(path)
        guard let first = parts.first.map(VaultPath.folded) else { return true }
        if first == DAVStore.reservedName.lowercased() || first == Vault.trashFolderName { return true }
        if parts.contains(where: { $0.hasPrefix(DAVStore.temporaryPrefix) }) { return true }
        if vault.isExcluded(path, isDirectory: isDirectory) { return true }
        let key = NoteAccess.key(path)
        if excluded.contains(where: { VaultPath.isDescendant(key, of: $0) }) { return true }
        // Asked anew each time: a journal closed while the agent runs takes no change from it.
        return protectedFolders.contains(path) || journals.isClosed(path)
    }
}

enum ACPSnapshotError: Error, CustomStringConvertible {
    case tooLarge(String)
    case unreadable
    case locksUnsupported

    var description: String {
        switch self {
        case .tooLarge(let what): "the vault is too large for an agent session (\(what))"
        case .unreadable: "the vault could not be copied"
        case .locksUnsupported:
            "the folder of the working copies does not support file locks (flock); set [acp] work_dir"
        }
    }
}

/// What the copy had when the agent got it (or when a change was last applied): the digest of the content the vault
/// had, and the size and the change time of the copy, so the next look can tell what the agent touched.
struct ACPBaseEntry: Sendable, Equatable {
    var hash: String
    var size: Int
    var changed: Int64
}

/// A file of the copy as it is now. `changed` is the status change time in nanoseconds (`ctime`): unlike the time of
/// modification an agent cannot set it, and it moves with every write.
struct ACPCopyFile: Sendable, Equatable {
    var size: Int
    var changed: Int64

    init(size: Int, changed: Int64) {
        self.size = size
        self.changed = changed
    }

    init(_ info: stat) {
        #if canImport(Darwin)
        let time = info.st_ctimespec
        #else
        let time = info.st_ctim
        #endif
        self.init(size: Int(info.st_size), changed: Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec))
    }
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
    let lock = NSLock()
    private var entries: [String: ACPBaseEntry] = [:]
    /// The paths of `entries` under the key of each of them and of every folder above it.
    private var entriesBelow: [String: Set<String>] = [:]
    /// The paths whose last change could not be applied because the vault changed meanwhile.
    private var conflicted: Set<String> = []
    /// The name the agent's version of a conflicting note will be saved under, as the client was told (kept, so that
    /// the end of the session uses it when it is still free).
    private var plannedNames: [String: String] = [:]
    /// Files that were looked at and are not applied (not notes, refused): not looked at again until they change.
    private var settled: [String: ACPCopyFile] = [:]
    private(set) var skipped = 0
    /// Notes applied to the vault in this session (for the limit of the session).
    private var appliedNotes = 0
    /// The held lock of the session (see ``removeStale(in:)``) and the device of the workspace.
    var lockDescriptor: Int32 = -1
    private(set) var device: dev_t = 0

    static let folderPrefix = "note62d-acp-"
    /// Tells the copies of this run in the log; the lock, not the name, says whether a copy is still in use.
    static let instance = String(UUID().uuidString.prefix(8)).lowercased()

    /// Copies the visible files of the vault. Throws ``ACPSnapshotError`` when they exceed the limits.
    init(policy: ACPViewPolicy, limits: ACPConfiguration, workDirectory: URL) throws {
        self.policy = policy
        let fileManager = FileManager.default
        directory = workDirectory.appendingPathComponent(
            Self.folderPrefix + "\(Self.instance)-" + UUID().uuidString, isDirectory: true)
        workspace = directory.appendingPathComponent("workspace", isDirectory: true)
        temporary = directory.appendingPathComponent("tmp", isDirectory: true)
        try fileManager.createDirectory(
            at: workDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try takeLock()
            try fileManager.createDirectory(
                at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            try fileManager.createDirectory(
                at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            var root = stat()
            guard stat(workspace.path, &root) == 0 else { throw ACPSnapshotError.unreadable }
            device = root.st_dev
            var totals = (files: 0, bytes: 0)
            try copy(from: policy.vault.rootURL, path: "", limits: limits, totals: &totals)
        } catch {
            remove()
            throw error
        }
    }

    deinit { remove() }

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
                // The size seen by `lstat` is only a first look: the file may have been replaced since, so what is
                // read is bounded again and the totals count the bytes that were really copied.
                guard let copied = try copyFile(url, to: child, limit: limits.maxFileBytes) else {
                    skipped += 1
                    continue
                }
                if copied < 0 { continue }
                totals.files += 1
                totals.bytes += copied
                guard totals.files <= limits.maxSnapshotFiles else { throw ACPSnapshotError.tooLarge("files") }
                guard totals.bytes <= limits.maxSnapshotBytes else { throw ACPSnapshotError.tooLarge("bytes") }
            default:
                continue  // links and special files are never followed
            }
        }
    }

    /// The number of bytes copied, -1 for a file that is left out on purpose (the payload of a locked note), nil for a
    /// file that is too large or cannot be read.
    func copyFile(_ source: URL, to path: String, limit: Int) throws -> Int? {
        guard let data = Self.contents(of: source, limit: limit) else { return nil }
        guard !Self.looksLocked(data) else { return -1 }
        let target = workspace.appendingPathComponent(path)
        guard
            FileManager.default.createFile(atPath: target.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw ACPSnapshotError.unreadable }
        guard let file = Self.fileInfo(target) else { throw ACPSnapshotError.unreadable }
        lock.withLock {
            record(path, ACPBaseEntry(hash: ContentHash.sha256Hex(data), size: file.size, changed: file.changed))
        }
        return data.count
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

    func url(of path: String) -> URL { workspace.appendingPathComponent(path) }

    // MARK: State of the paths

    func base(of path: String) -> ACPBaseEntry? { lock.withLock { entries[path] } }
    var basePaths: [String] { lock.withLock { Array(entries.keys) } }
    /// The paths of the given files at and below `path`, however it is spelled.
    func basePaths(atOrBelow path: String) -> [String] {
        lock.withLock { Array(entriesBelow[NoteAccess.key(path)] ?? []) }
    }

    /// Sets or drops an entry and keeps the index of the folders with it; the lock is held by the caller.
    private func record(_ path: String, _ entry: ACPBaseEntry?) {
        let listed = entries[path] != nil
        entries[path] = entry
        guard listed != (entry != nil) else { return }
        var parts = VaultPath.components(NoteAccess.key(path))
        while !parts.isEmpty {
            let key = parts.joined(separator: "/")
            if entry == nil {
                entriesBelow[key]?.remove(path)
                if entriesBelow[key]?.isEmpty == true { entriesBelow[key] = nil }
            } else {
                entriesBelow[key, default: []].insert(path)
            }
            parts.removeLast()
        }
    }

    func setBase(_ path: String, hash: String, of file: ACPCopyFile) {
        lock.withLock { record(path, ACPBaseEntry(hash: hash, size: file.size, changed: file.changed)) }
    }

    func dropBase(_ path: String) { lock.withLock { record(path, nil) } }

    var applied: Int { lock.withLock { appliedNotes } }
    func countApplied() { lock.withLock { appliedNotes += 1 } }

    func settle(_ path: String, _ file: ACPCopyFile) { lock.withLock { settled[path] = file } }
    func isSettled(_ path: String, _ file: ACPCopyFile) -> Bool { lock.withLock { settled[path] == file } }

    func markConflict(_ path: String) { lock.withLock { _ = conflicted.update(with: path) } }
    func clearConflict(_ path: String) {
        lock.withLock {
            conflicted.remove(path)
            plannedNames[path] = nil
        }
    }
    func plannedConflictName(_ path: String) -> String? { lock.withLock { plannedNames[path] } }
    func planConflictName(_ name: String, for path: String) { lock.withLock { plannedNames[path] = name } }
    var conflicts: [String] { lock.withLock { conflicted.sorted() } }
}

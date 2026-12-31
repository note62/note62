import Foundation
import MCPKit
import SyncKit
import VaultKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The state `note62d` keeps for a vault outside of it: the version history and the audit log. It is never served
/// (WebDAV and MCP see only the vault), never deleted by rebuilding the index.
///
/// ```
/// <state>/history/      index.json and blobs/   (the format of the app, docs/06, but a folder of its own)
/// <state>/audit.log     one JSON line per write, audit.log.1 … older
/// <state>/*.lock        locks between the server and `note62d restore` (never deleted, empty)
/// ```
struct VaultState: Sendable {
    let directory: URL

    var historyDirectory: URL { directory.appendingPathComponent("history", isDirectory: true) }
    /// Held while the history is read, changed and saved (the server and `note62d restore` are two processes).
    var historyLock: URL { directory.appendingPathComponent("history.lock") }
    /// Held while the server or `note62d restore` changes a note.
    var writeLock: URL { directory.appendingPathComponent("write.lock") }

    /// The state folder of a vault when the configuration does not name one: a folder `note62d` next to the index
    /// (inside the folder of the vault in `Application Support/Note62` when the index is in its default place), never
    /// the folder of the app itself, which keeps its own history there; or beside an index folder given in the
    /// configuration, as `<index folder>-state`.
    static func defaultDirectory(
        configured: String?, index: URL, indexIsDefault: Bool, name: String, shared: Bool
    ) -> URL {
        if let configured { return URL(fileURLWithPath: configured, isDirectory: true) }
        if !indexIsDefault {
            return index.deletingLastPathComponent().appendingPathComponent(
                index.lastPathComponent + "-state", isDirectory: true)
        }
        let parent = index.deletingLastPathComponent()
        return parent.appendingPathComponent(shared ? "note62d-" + name : "note62d", isDirectory: true)
    }
}

/// A lock between processes: the file is created with the rights of the owner only and never followed as a link.
/// `flock` is released by the system when the process ends, whatever the way.
enum ProcessLock {
    struct Failure: Error, CustomStringConvertible {
        var description: String
        /// The lock stayed taken for the whole wait (as opposed to a lock that cannot be used at all).
        var timedOut = false
    }

    private static func openLockFile(_ url: URL) throws -> Int32 {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let descriptor = open(url.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure(description: "cannot open the lock file \(url.lastPathComponent)") }
        return descriptor
    }

    /// Waits for the lock without blocking a thread of the caller (other processes hold it for a moment).
    static func exclusive<T>(at url: URL, timeout: TimeInterval = 60, _ body: () async throws -> T) async throws -> T {
        let descriptor = try openLockFile(url)
        defer { close(descriptor) }
        let deadline = Date().addingTimeInterval(timeout)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, Date() < deadline else {
                throw Failure(description: "the lock \(url.lastPathComponent) is held by another process")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        defer { flock(descriptor, LOCK_UN) }
        return try await body()
    }

    /// The same for code that runs on a queue of its own (the writes of WebDAV): waits for the lock at most `timeout`
    /// seconds, so a stopped process that holds it cannot hold every write of the server for ever. (`flock` does not
    /// work reliably on network file systems such as NFS: keep the state folder on a local disk.)
    static func exclusiveBlocking<T>(at url: URL, timeout: TimeInterval = 15, _ body: () throws -> T) throws -> T {
        let descriptor = try openLockFile(url)
        defer { close(descriptor) }
        let deadline = Date().addingTimeInterval(timeout)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else {
                throw Failure(description: "cannot lock \(url.lastPathComponent)")
            }
            guard Date() < deadline else { throw Failure(description: "timeout", timedOut: true) }
            usleep(20_000)
        }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    /// Creates the folder of the lock file and opens the file once: finds at start that the state folder cannot be
    /// used, not at the first write.
    static func prepare(_ url: URL) throws {
        close(try openLockFile(url))
    }
}

/// Keeps what an agent replaces in the version history of the vault (docs/06) in a folder of its own: a write can be
/// undone with `note62d restore`. The index of the history is read, changed and saved under a lock between processes
/// (the server and the command line), from a fresh read each time, so neither works from a stale copy. The history
/// is kept under `maxBytes`: the oldest versions go first.
struct AgentHistory: NoteVersionRecorder {
    let state: VaultState
    let maxBytes: Int64
    let device: String

    init(state: VaultState, maxBytes: Int64, device: String = "note62d") {
        self.state = state
        self.maxBytes = maxBytes
        self.device = device
    }

    private func history() -> StoredVersionHistory {
        StoredVersionHistory(
            storage: FileVersionHistoryStorage(directory: state.historyDirectory), deviceName: device)
    }

    func preserve(path: String, data: Data, tool: String, protecting: [String]) async throws -> String? {
        try await ProcessLock.exclusive(at: state.historyLock) {
            let history = history()
            try await history.preserve(path: path, data: data, reason: .replacedByAgent)
            let hash = ContentHash.sha256Hex(data)
            let id = try await history.versions(of: path).first { $0.hash == hash }?.id
            try await history.trim(toBytes: maxBytes, protecting: Set(protecting + (id.map { [$0] } ?? [])))
            return id
        }
    }

    /// Forgets every version of the paths for which `matches` is true (the notes that were locked since), returns how
    /// many were removed.
    @discardableResult
    func forget(where matches: @escaping @Sendable (String) -> Bool) async throws -> Int {
        try await ProcessLock.exclusive(at: state.historyLock) { try await history().forget(where: matches) }
    }

    func forget(version: String) async throws {
        try await ProcessLock.exclusive(at: state.historyLock) { try await history().forget(versionIDs: [version]) }
    }

    func versions(of path: String) async throws -> [NoteVersionInfo] {
        try await ProcessLock.exclusive(at: state.historyLock) {
            try await history().versions(of: path).map {
                NoteVersionInfo(id: $0.id, date: $0.time, size: Int($0.size), reason: $0.reason.rawValue)
            }
        }
    }

    func data(ofVersion id: String, path: String) async throws -> Data {
        try await ProcessLock.exclusive(at: state.historyLock) {
            let history = history()
            guard let version = try await history.versions(of: path).first(where: { $0.id == id }) else {
                throw ToolError("Version not found: \(id)")
            }
            return try await history.data(for: version)
        }
    }

    func forget(path: String) async throws {
        let key = NoteAccess.key(path)
        try await forget { NoteAccess.key($0) == key }
    }

    /// The paths that have versions.
    func paths() async throws -> [String] {
        try await history().paths()
    }
}

/// Runs the file changes of the MCP tools on the queue of the WebDAV writes of the vault, so that an agent and a sync
/// client never write at the same moment (docs/13). Every change that goes through that queue also holds the lock of
/// the vault between processes (`DAVStore.commitLock`), so `note62d restore` does not write at the same moment either.
struct DAVWriteSerializer: WriteSerializer {
    let store: DAVStore

    func exclusively<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await store.exclusively(work)
    }
}

extension DAVStore {
    /// Runs `work` on the serial queue that every change of the vault goes through (commits of uploads, `DELETE`,
    /// `MKCOL`, `MOVE`), so that it cannot interleave with them. The write tools of MCP change files this way.
    func exclusively<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await run(on: changes) { [self] in
            // The tools of MCP do not say which paths they wrote: whatever they did, everything may have changed.
            defer { folderVersions.changedEverything() }
            return try work()
        }
    }
}

/// The version history of a vault and the way back (`note62d history`, `note62d restore`): what the agents' writes
/// replaced is kept there, and restoring a version first keeps the current text, so a restore can be undone too.
/// It works while the server runs: it takes the same locks as the server and replaces a note only if it still has the
/// text it was read with, so a write that happens at the same moment is never overwritten.
public struct VaultHistory: Sendable {
    public let vault: Vault
    let state: VaultState
    let name: String
    let excluded: [String]
    let audit: AuditLog
    let maxBytes: Int64

    /// Opens the history of the vault `name` (the only vault when `nil`) of a configuration, for the command line
    /// and the tests.
    public init(configuration: ServerConfiguration, vault name: String? = nil) throws {
        let found = try NoteServer.openedVault(configuration, named: name)
        let entry = found.configuration
        vault = found.vault
        state = VaultState(directory: found.state)
        self.name = entry.name
        excluded = entry.excludedFolders
        maxBytes = Int64(configuration.limits.historyMaxBytes)
        audit = AuditLog(
            vault: entry.name, directory: found.state, maxBytes: configuration.auditMaxBytes,
            keep: configuration.auditKeep)
    }

    private var history: StoredVersionHistory {
        StoredVersionHistory(
            storage: FileVersionHistoryStorage(directory: state.historyDirectory), deviceName: "note62d")
    }

    /// The saved versions of a note, newest first.
    public func versions(of path: String) async throws -> [HistoryVersion] {
        try await history.versions(of: path)
    }

    /// Puts a saved version back (the newest when `versionID` is nil). Returns the version restored. A note that is
    /// locked now, lies in a protected folder or is not a place for agents is refused. The restore goes to the audit
    /// log like a write of a tool, with the token name `cli`.
    @discardableResult
    public func restore(_ path: String, versionID: String? = nil) async throws -> HistoryVersion {
        let clean = vault.existingSpelling(of: VaultPath.components(path).joined(separator: "/"))
        do {
            try WriteGuard(vault: vault, excludedFolders: excluded).check(clean)
        } catch let error as ToolError {
            try? await record(clean, .refused, "restore refused", nil)
            throw HistoryRestoreError(message: error.message)
        }
        // Like a tool: no change that cannot be logged.
        do {
            try await audit.prepare()
        } catch {
            throw HistoryRestoreError(
                message: "The audit log cannot be written, so nothing was restored: \(error)")
        }
        let restored: HistoryVersion
        do {
            restored = try await ProcessLock.exclusive(at: state.writeLock) {
                try await ProcessLock.exclusive(at: state.historyLock) { try await restoreLocked(clean, versionID) }
            }
        } catch let error as HistoryRestoreError {
            try? await record(clean, .refused, "restore refused", nil)
            throw error
        } catch {
            try? await record(clean, .failed, "restore failed", versionID)
            throw error
        }
        do {
            try await record(clean, .applied, "restored a version", restored.id)
        } catch {
            throw HistoryRestoreError(
                message: "The version \(restored.id) was restored (the note HAS been changed), but the audit log "
                    + "could not be written: \(error)")
        }
        return restored
    }

    private func restoreLocked(_ path: String, _ versionID: String?) async throws -> HistoryVersion {
        // Checked again now that nobody else writes: the owner may have locked the note while this waited for the lock.
        do {
            try WriteGuard(vault: vault, excludedFolders: excluded).check(path)
        } catch let error as ToolError {
            throw HistoryRestoreError(message: error.message)
        }
        let history = history
        let all = try await history.versions(of: path)
        let found: HistoryVersion? = versionID.map { id in all.first { $0.id == id } } ?? all.first
        guard let version = found else { throw HistoryError.versionNotFound(versionID ?? path) }
        try await VersionRestorer(history: history, local: VaultLocalStore(vault: vault)).restore(version)
        // The text the restore replaced is a version now: keep the history under its size, but not at its cost.
        let kept = try await history.versions(of: path).first { $0.reason == .beforeRestore }?.id
        try await history.trim(toBytes: maxBytes, protecting: Set([version.id] + (kept.map { [$0] } ?? [])))
        return version
    }

    private func record(
        _ path: String, _ outcome: WriteOutcome, _ summary: String, _ version: String?
    ) async throws {
        let entry = WriteAuditEntry(
            time: Date(), token: "cli", tool: "restore", path: path, outcome: outcome, summary: summary,
            version: version)
        try await audit.append(entry)
    }
}

/// `note62d restore` refused a path (what the tools would refuse too).
public struct HistoryRestoreError: Error, CustomStringConvertible {
    public var message: String
    public var description: String { message }
}

/// Runs the cleaning of the history of locked notes apart from the stream of events and coalesces the requests: at
/// most one run every `interval`, and a request that comes during the wait or a run is served by one more run at the
/// end of the window (so the last event is never lost).
actor HistoryCleaner {
    private let interval: TimeInterval
    private var work: @Sendable () async -> Void = {}
    private var pending = false
    private var running = false
    private var lastRun = Date.distantPast

    init(interval: TimeInterval = 2) {
        self.interval = interval
    }

    func setWork(_ work: @escaping @Sendable () async -> Void) {
        self.work = work
    }

    func request() {
        pending = true
        guard !running else { return }
        running = true
        Task { await loop() }
    }

    private func loop() async {
        while pending {
            let wait = interval - Date().timeIntervalSince(lastRun)
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            pending = false
            lastRun = Date()
            await work()
        }
        running = false
    }
}

/// Tells whether the folder with the markers of the protected folders (`.note62/locked-folders`) changed since the
/// last look: the names, sizes and modification times of the files in it.
final class MarkerWatch: @unchecked Sendable {
    private let folder: URL
    private let lock = NSLock()
    private var last: String?

    init(vault: Vault) {
        folder = vault.rootURL.appendingPathComponent(".note62/locked-folders", isDirectory: true)
    }

    /// True when the markers are not what they were at the last call (the first call only remembers).
    func changed() -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let signature = names.sorted().map { name -> String in
            let attributes = try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
            let time = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\(name):\(attributes?[.size] as? Int ?? 0):\(time)"
        }.joined(separator: "|")
        return lock.withLock {
            defer { last = signature }
            return last != nil && last != signature
        }
    }
}

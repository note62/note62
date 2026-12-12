import Foundation
import MCPKit
import SyncKit
import VaultKit

/// The state `note62d` keeps for a vault outside of it: the version history and the audit log. It is never served
/// (WebDAV and MCP see only the vault), never deleted by rebuilding the index.
///
/// ```
/// <state>/history/    index.json and blobs/   (the same format as the app: docs/06)
/// <state>/audit.log   one JSON line per write, audit.log.1 … older
/// ```
struct VaultState: Sendable {
    let directory: URL

    var historyDirectory: URL { directory.appendingPathComponent("history", isDirectory: true) }

    /// The state folder of a vault when the configuration does not name one: next to the index (the app's own layout
    /// `Application Support/Note62/<vaultID>/{index,history}` when the index is in its default place), or beside an
    /// index folder given in the configuration, as `<index folder>-state`.
    static func defaultDirectory(
        configured: String?, index: URL, indexIsDefault: Bool, name: String, shared: Bool
    ) -> URL {
        if let configured { return URL(fileURLWithPath: configured, isDirectory: true) }
        if !indexIsDefault {
            return index.deletingLastPathComponent().appendingPathComponent(
                index.lastPathComponent + "-state", isDirectory: true)
        }
        let parent = index.deletingLastPathComponent()
        return shared ? parent.appendingPathComponent("state-" + name, isDirectory: true) : parent
    }
}

/// Keeps what an agent replaces in the version history of the vault (docs/06), the same files the app reads: a write
/// can be undone with `note62d restore`.
struct AgentHistory: NoteVersionRecorder {
    let history: StoredVersionHistory

    init(directory: URL, device: String = "note62d") {
        history = StoredVersionHistory(storage: FileVersionHistoryStorage(directory: directory), deviceName: device)
    }

    func preserve(path: String, data: Data, tool: String) async throws -> String? {
        try await history.preserve(path: path, data: data, reason: .replacedByAgent)
        let hash = ContentHash.sha256Hex(data)
        return try await history.versions(of: path).first { $0.hash == hash }?.id
    }
}

/// Runs the file changes of the MCP tools on the queue of the WebDAV writes of the vault, so that an agent and a sync
/// client never write at the same moment (docs/13).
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
        try await run(on: changes, work)
    }
}

/// The version history of a vault and the way back (`note62d history`, `note62d restore`): what the agents' writes
/// replaced is kept there, and restoring a version first keeps the current text, so a restore can be undone too.
public struct VaultHistory: Sendable {
    public let vault: Vault
    let history: StoredVersionHistory

    /// Opens the history of the vault `name` (the only vault when `nil`) of a configuration, for the command line
    /// and the tests. The server need not be stopped: every write is atomic.
    public init(configuration: ServerConfiguration, vault name: String? = nil) throws {
        let entries = configuration.vaults
        let entry: VaultConfiguration
        if let name {
            guard let found = entries.first(where: { $0.name == name }) else {
                throw ConfigurationError("There is no vault named '\(name)'.")
            }
            entry = found
        } else {
            guard entries.count == 1 else {
                throw ConfigurationError("The configuration has several vaults: say which one with --vault <name>.")
            }
            entry = entries[0]
        }
        let opened = try Vault.open(at: URL(fileURLWithPath: entry.path, isDirectory: true))
        vault = opened
        let directory = try NoteServer.stateDirectory(
            for: entry, vault: opened, shared: entries.count > 1)
        history = StoredVersionHistory(
            storage: FileVersionHistoryStorage(directory: VaultState(directory: directory).historyDirectory),
            deviceName: "note62d")
    }

    /// The saved versions of a note, newest first.
    public func versions(of path: String) async throws -> [HistoryVersion] {
        try await history.versions(of: path)
    }

    /// Puts a saved version back (the newest when `versionID` is nil). Returns the version restored.
    @discardableResult
    public func restore(_ path: String, versionID: String? = nil) async throws -> HistoryVersion {
        let all = try await history.versions(of: path)
        let found: HistoryVersion? = versionID.map { id in all.first { $0.id == id } } ?? all.first
        guard let version = found else { throw HistoryError.versionNotFound(versionID ?? path) }
        try await VersionRestorer(history: history, local: VaultLocalStore(vault: vault)).restore(version)
        return version
    }
}

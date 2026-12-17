import Foundation
import IndexKit
import MCPKit
import SyncKit
import VaultKit

// What the write tools of the MCP server need in the app (docs/08, "MCP server Note62"): the version history that
// keeps the text a write replaces, and the audit log. They live in the folder of the vault in Application Support,
// outside the vault, so they are neither synchronized nor part of a copy of the vault.

/// Keeps what an agent replaces in the version history of the vault (the one the synchronization keeps, docs/06), so
/// a change of an agent can be undone like any other.
///
/// The synchronization uses the same instance of the history (``SharedVersionHistories``): the history keeps its index
/// in memory, so two instances on one folder would overwrite each other's versions. The version is read back after it
/// was saved, and when it is not there the write is not made.
struct AgentVaultHistory: NoteVersionRecorder {
    let directory: URL
    let deviceName: String
    let maxBytes: Int64

    init(directory: URL, deviceName: String = "Note62", maxBytes: Int64 = 512 * 1_048_576) {
        self.directory = directory
        self.deviceName = deviceName
        self.maxBytes = maxBytes
    }

    private func history() -> StoredVersionHistory {
        SharedVersionHistories.history(directory: directory, deviceName: deviceName)
    }

    func preserve(path: String, data: Data, tool: String, protecting: [String]) async throws -> String? {
        let history = history()
        let hash = ContentHash.sha256Hex(data)
        // The version must be there in full: an entry of the index whose content is missing is no version. Such an
        // entry is dropped once and the text is kept again (the history skips a text that the newest entry has).
        for attempt in 0..<2 {
            try await history.preserve(path: path, data: data, reason: .replacedByAgent)
            guard let version = try await history.versions(of: path).first(where: { $0.hash == hash }) else { break }
            if (try? await history.data(for: version)) == data {
                _ = try await history.trim(toBytes: maxBytes, protecting: Set(protecting + [version.id]))
                return version.id
            }
            if attempt == 0 { _ = try await history.forget(versionIDs: [version.id]) }
        }
        throw ToolError("The earlier text could not be kept in the version history. Nothing was changed.")
    }

    func forget(path: String) async throws {
        let key = NoteAccess.key(path)
        _ = try await history().forget { NoteAccess.key($0) == key }
    }

    func forget(version: String) async throws {
        _ = try await history().forget(versionIDs: [version])
    }

    /// Forgets the versions an agent's write kept of notes that are being locked with a password: their plain text
    /// must not stay in the history (docs/16). The versions of the synchronization are not touched, it seals them
    /// itself (`SyncEngine.sealOwnLock`).
    func forgetAgentVersions(of paths: [String]) async {
        let keys = Set(paths.map(NoteAccess.key))
        await forgetAgentVersions { keys.contains(NoteAccess.key($0)) }
    }

    /// Like ``forgetAgentVersions(of:)``, but the failure is not swallowed and the result is checked: it throws when the
    /// history cannot be read or written or an agent version of the notes is still there afterwards. A lock that
    /// reported success must not leave their plain text behind. Also removes the readable blobs that an earlier
    /// failed forgetting left without a version.
    func forgetAgentVersionsOrThrow(of paths: [String]) async throws {
        let keys = Set(paths.map(NoteAccess.key))
        let history = history()
        var doomed: Set<String> = []
        for path in try await history.paths() where keys.contains(NoteAccess.key(path)) {
            doomed.formUnion(try await history.versions(of: path).filter { $0.reason == .replacedByAgent }.map(\.id))
        }
        _ = try await history.forget(versionIDs: doomed)
        for path in try await history.paths() where keys.contains(NoteAccess.key(path)) {
            let rest = try await history.versions(of: path).filter { $0.reason == .replacedByAgent }
            if !rest.isEmpty { throw CocoaError(.fileWriteUnknown) }
        }
    }

    /// Forgets the agent's versions of notes that were locked since (the plain file is gone, the locked one is
    /// there): what a lock that was not told about them, or an app that ended too early, left behind.
    func forgetAgentVersionsOfLockedNotes(in vault: Vault) async {
        let root = vault.rootURL
        await forgetAgentVersions { path in
            guard !path.lowercased().hasSuffix(Vault.lockedSuffix) else { return false }
            return FileManager.default.fileExists(atPath: root.appendingPathComponent(path + Vault.lockedSuffix).path)
        }
    }

    /// Forgets the agent's versions of notes that are no longer anywhere: not a plain file in the vault, not in the
    /// trash (a note that was renamed or moved keeps its versions under the old path, which a lock does not know).
    /// Notes in the trash keep theirs, so they can be restored.
    func forgetOrphanedAgentVersions(in vault: Vault) async {
        let root = vault.rootURL
        let trashed = ((try? vault.listTrash()) ?? []).map { $0.path.lowercased() }
        await forgetAgentVersions { path in
            if FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) { return false }
            let tail = "/" + path.lowercased()
            return !trashed.contains { $0.hasSuffix(tail) }
        }
    }

    private func forgetAgentVersions(where matches: @Sendable (String) -> Bool) async {
        let history = history()
        guard let paths = try? await history.paths() else { return }
        var doomed: Set<String> = []
        for path in paths where matches(path) {
            let versions = (try? await history.versions(of: path)) ?? []
            doomed.formUnion(versions.filter { $0.reason == .replacedByAgent }.map(\.id))
        }
        guard !doomed.isEmpty else { return }
        _ = try? await history.forget(versionIDs: doomed)
    }
}

/// The audit log of the writes of agents: one JSON object per line, never the text of a note. It is rotated at
/// `maxBytes` (the older file is kept once as `.1`), so it cannot fill the disk.
actor AgentWriteAudit: WriteAuditSink {
    let url: URL
    let vault: String
    let maxBytes: Int

    init(directory: URL, vault: String, maxBytes: Int = 1_048_576) {
        url = directory.appendingPathComponent("mcp-audit.log")
        self.vault = vault
        self.maxBytes = maxBytes
    }

    func prepare() throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }
        // An existing log that cannot be written (the permissions changed) is found now, before a note is changed.
        try FileHandle(forWritingTo: url).close()
    }

    func append(_ entry: WriteAuditEntry) throws {
        try prepare()
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size > maxBytes {
            let older = url.appendingPathExtension("1")
            try? FileManager.default.removeItem(at: older)
            try FileManager.default.moveItem(at: url, to: older)
            try prepare()
        }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((Self.line(entry, vault: vault) + "\n").utf8))
        try handle.synchronize()
    }

    static func line(_ entry: WriteAuditEntry, vault: String) -> String {
        var object: [String: JSONValue] = [
            "time": .string(entry.time.ISO8601Format()), "vault": .string(vault), "token": .string(entry.token),
            "tool": .string(entry.tool), "outcome": .string(entry.outcome.rawValue),
            "summary": .string(entry.summary),
        ]
        if let path = entry.path { object["path"] = .string(path) }
        if let destination = entry.destination { object["to"] = .string(destination) }
        if let version = entry.version { object["version"] = .string(version) }
        if let proposal = entry.proposal { object["proposal"] = .string(proposal) }
        return JSONValue.object(object).serializedString()
    }
}

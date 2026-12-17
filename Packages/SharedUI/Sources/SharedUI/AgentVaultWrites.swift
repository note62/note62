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
        try await history.preserve(path: path, data: data, reason: .replacedByAgent)
        let hash = ContentHash.sha256Hex(data)
        guard let id = try await history.versions(of: path).first(where: { $0.hash == hash })?.id else {
            throw ToolError("The earlier text could not be kept in the version history. Nothing was changed.")
        }
        _ = try await history.trim(toBytes: maxBytes, protecting: Set(protecting + [id]))
        return id
    }

    func forget(path: String) async throws {
        let key = NoteAccess.key(path)
        _ = try await history().forget { NoteAccess.key($0) == key }
    }

    func forget(version: String) async throws {
        _ = try await history().forget(versionIDs: [version])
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

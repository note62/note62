import Foundation
import MCPKit

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The audit log of the writes of agents (docs/13): one JSON object per line, appended and flushed to disk before
/// the call that made the change returns. It says who (the name of the token, never the secret), when, which tool,
/// which path, what happened and a short summary; the text of a note is never in it.
///
/// It lives in the state folder of the vault, outside the vault: neither WebDAV nor the MCP tools can read, change or
/// delete it. The file is created with mode 600 in a folder with mode 700, opened without following links. When it
/// grows over `maxBytes` it is renamed to `audit.log.1` (older ones move up, at most `keep` are kept), so it can
/// never fill the disk by itself.
actor AuditLog: WriteAuditSink {
    static let fileName = "audit.log"
    static let defaultMaxBytes = 5 * 1_048_576
    static let defaultKeep = 5

    private let vault: String
    private let directory: URL
    private let maxBytes: Int
    private let keep: Int
    private var prepared = false

    init(vault: String, directory: URL, maxBytes: Int = defaultMaxBytes, keep: Int = defaultKeep) {
        self.vault = vault
        self.directory = directory
        self.maxBytes = max(maxBytes, 4096)
        self.keep = max(keep, 1)
    }

    var url: URL { directory.appendingPathComponent(Self.fileName) }

    func prepare() throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Opening for append proves the log can be written (permissions, a full disk is found at the first append).
        let descriptor = try openForAppend()
        close(descriptor)
        prepared = true
    }

    func append(_ entry: WriteAuditEntry) throws {
        if !prepared { try prepare() }
        let line = Self.line(entry, vault: vault)
        let data = Data((line + "\n").utf8)
        try rotateIfNeeded(adding: data.count)
        let descriptor = try openForAppend()
        defer { close(descriptor) }
        var offset = 0
        try data.withUnsafeBytes { buffer in
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw AuditError.write(String(cString: strerror(errno)))
                }
                offset += written
            }
        }
        // The line is on the disk before the answer goes back to the agent.
        guard fsync(descriptor) == 0 else { throw AuditError.write(String(cString: strerror(errno))) }
    }

    /// The text of a line: keys sorted, so the log is easy to read and to compare.
    static func line(_ entry: WriteAuditEntry, vault: String) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var object: [String: JSONValue] = [
            "time": .string(formatter.string(from: entry.time)),
            "vault": .string(vault), "token": .string(entry.token), "tool": .string(entry.tool),
            "outcome": .string(entry.outcome.rawValue), "summary": .string(entry.summary),
        ]
        if let path = entry.path { object["path"] = .string(path) }
        if let destination = entry.destination { object["to"] = .string(destination) }
        if let version = entry.version { object["version"] = .string(version) }
        if let proposal = entry.proposal { object["proposal"] = .string(proposal) }
        return JSONValue.object(object).serializedString()
    }

    // MARK: Files

    enum AuditError: Error, Equatable {
        case open(String)
        case write(String)
    }

    private func openForAppend() throws -> Int32 {
        // `O_NOFOLLOW`: the log is never written through a link somebody put in its place.
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw AuditError.open(String(cString: strerror(errno))) }
        return descriptor
    }

    private func size() -> Int {
        var info = stat()
        return lstat(url.path, &info) == 0 ? Int(info.st_size) : 0
    }

    private func rotateIfNeeded(adding: Int) throws {
        guard size() > 0, size() + adding > maxBytes else { return }
        let manager = FileManager.default
        func numbered(_ number: Int) -> URL { directory.appendingPathComponent("\(Self.fileName).\(number)") }
        try? manager.removeItem(at: numbered(keep))
        for number in stride(from: keep - 1, through: 1, by: -1) {
            guard manager.fileExists(atPath: numbered(number).path) else { continue }
            try manager.moveItem(at: numbered(number), to: numbered(number + 1))
        }
        try manager.moveItem(at: url, to: numbered(1))
    }
}

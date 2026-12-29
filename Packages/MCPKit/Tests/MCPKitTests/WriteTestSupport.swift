import Foundation
import IndexKit
import VaultKit

@testable import MCPKit

/// The audit log of a test, in memory. `failPrepare` and `failAppend` make it refuse.
final class MemoryAudit: WriteAuditSink, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [WriteAuditEntry] = []
    private var prepareFails = false
    private var appendFails = false

    var entries: [WriteAuditEntry] { lock.withLock { stored } }
    var failPrepare: Bool {
        get { lock.withLock { prepareFails } }
        set { lock.withLock { prepareFails = newValue } }
    }
    var failAppend: Bool {
        get { lock.withLock { appendFails } }
        set { lock.withLock { appendFails = newValue } }
    }

    struct Failure: Error {}

    func prepare() async throws {
        if failPrepare { throw Failure() }
    }

    func append(_ entry: WriteAuditEntry) async throws {
        if failAppend { throw Failure() }
        lock.withLock { stored.append(entry) }
    }
}

/// The history of a test, in memory. `onPreserve` runs before a version is stored (a test changes the note there,
/// like a second writer would).
final class MemoryHistory: NoteVersionRecorder, @unchecked Sendable {
    struct Saved {
        var path: String
        var data: Data
        var tool: String
        var id: String
        var client: String?
    }

    private let lock = NSLock()
    private var stored: [Saved] = []
    private var hook: (@Sendable (String) -> Void)?
    private var failing = false

    var versions: [Saved] { lock.withLock { stored } }
    var clients: [String?] { versions.map(\.client) }
    var fails: Bool {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    func onPreserve(_ body: (@Sendable (String) -> Void)?) {
        lock.withLock { hook = body }
    }

    func preserve(path: String, data: Data, tool: String, protecting: [String]) async throws -> String? {
        try await preserve(path: path, data: data, tool: tool, client: nil, protecting: protecting)
    }

    func preserve(
        path: String, data: Data, tool: String, client: String?, protecting: [String]
    ) async throws -> String? {
        let (run, fail) = lock.withLock { (hook, failing) }
        if fail { throw MemoryAudit.Failure() }
        run?(path)
        return lock.withLock {
            let id = "v\(stored.count + 1)"
            stored.append(Saved(path: path, data: data, tool: tool, id: id, client: client))
            protected.append(protecting)
            return id
        }
    }

    /// What each call to `preserve` asked to protect, in the order of the calls.
    var protectedLists: [[String]] { lock.withLock { protected } }
    private var protected: [[String]] = []

    func forget(version: String) async throws {
        lock.withLock { stored.removeAll { $0.id == version } }
    }

    func forget(path: String) async throws {
        lock.withLock { stored.removeAll { $0.path == path } }
    }

    func versions(of path: String) async throws -> [NoteVersionInfo] {
        lock.withLock {
            stored.filter { $0.path == path }.reversed().map {
                NoteVersionInfo(
                    id: $0.id, date: WriteEnv.now, size: $0.data.count, reason: "replacedByAgent", client: $0.client)
            }
        }
    }

    func data(ofVersion id: String, path: String) async throws -> Data {
        guard let found = lock.withLock({ stored.first { $0.id == id && $0.path == path } }) else {
            throw ToolError("Version not found: \(id)")
        }
        return found.data
    }
}

/// A copy of the sample vault with the read and the write tools of one token.
final class WriteEnv: @unchecked Sendable {
    let env: Env
    let audit = MemoryAudit()
    let history = MemoryHistory()
    let server: MCPServer
    private var nextID = 1000

    var root: URL { env.root }

    /// The reference date of the sample vault (README): Thursday 2026-12-10, noon in Prague.
    static let now = Date(timeIntervalSince1970: 1_796_900_400)

    init(
        proposals: Bool = false, excluded: [String] = ["Resources"], ignore: IgnoreRules? = nil,
        prepare: (URL) throws -> Void = { _ in },
        serializer: any WriteSerializer = LocalWriteSerializer(),
        configure: (inout NoteWriteConfiguration) -> Void = { _ in }
    ) async throws {
        env = try await Env(excluded: excluded, ignore: ignore, prepare: prepare)
        var notes = env.configuration
        notes.clock = { WriteEnv.now }
        notes.timeZone = TimeZone(identifier: "Europe/Prague") ?? .gmt
        var configuration = NoteWriteConfiguration(notes: notes, serializer: serializer, history: history, audit: audit)
        configuration.maxInputBytes = 4096
        configure(&configuration)
        server = MCPServer(
            info: MCPServerInfo(name: "test", version: "0"),
            tools: readOnlyNoteTools(notes) + habitTools(notes)
                + noteWriteTools(configuration, actor: WriteActor(name: "agent-one", proposalsOnly: proposals))
                + habitWriteTools(configuration, actor: WriteActor(name: "agent-one", proposalsOnly: proposals)))
    }

    func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> ToolResult {
        nextID += 1
        let line: JSONValue = [
            "jsonrpc": "2.0", "id": .int(nextID), "method": "tools/call",
            "params": ["name": .string(tool), "arguments": .object(arguments), "_meta": Env.modernMeta],
        ]
        guard let data = await server.handle(line: line.serialized()), let response = JSONValue.parse(data) else {
            return ToolResult(isError: true, text: "", data: nil)
        }
        let result = response["result"]
        let text = result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        return ToolResult(
            isError: result?["isError"]?.boolValue ?? true, text: text, data: result?["structuredContent"])
    }

    func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    /// Every log line, as one text: tests check that no note text got into it.
    var auditText: String {
        audit.entries.map {
            [$0.token, $0.tool, $0.path ?? "", $0.destination ?? "", $0.outcome.rawValue, $0.summary, $0.version ?? ""]
                .joined(separator: " | ")
        }.joined(separator: "\n")
    }
}

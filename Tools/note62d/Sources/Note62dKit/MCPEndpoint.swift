import Foundation
import MCPKit

/// The Streamable HTTP transport of MCP on top of `MCPKit` (docs/13): a client POSTs one JSON-RPC message to
/// `/mcp` and gets the JSON-RPC response as `application/json`, or `202 Accepted` for a notification. The server
/// never starts a stream of its own, so `GET` is refused.
///
/// A connection of the legacy revisions starts with `initialize`, which gives the session an `Mcp-Session-Id`;
/// every session has its own protocol core (the core remembers the handshake). Requests of the modern revision
/// carry everything they need and are served by one core per permission.
///
/// Which tools a token sees is decided here by its permission: a token with `read` gets a core that has only
/// the read-only tools, and a call of a write tool is answered with `403` before it reaches the core.
final class MCPEndpoint: Sendable {
    struct Reply: Sendable {
        var status: Int
        var body: Data?
        var sessionID: String?
    }

    private let tools: [MCPTool]
    private let info: MCPServerInfo
    private let instructions: String
    private let log: @Sendable (String) -> Void
    private let stateless: [Permission: MCPServer]
    private let writeToolNames: Set<String>
    private let sessions = SessionStore()

    init(tools: [MCPTool], info: MCPServerInfo, instructions: String, log: @escaping @Sendable (String) -> Void) {
        self.tools = tools
        self.info = info
        self.instructions = instructions
        self.log = log
        writeToolNames = Set(tools.filter { !$0.readOnly }.map(\.name))
        stateless = [
            .read: Self.makeServer(.read, tools, info, instructions, log),
            .write: Self.makeServer(.write, tools, info, instructions, log),
        ]
    }

    private static func makeServer(
        _ permission: Permission, _ tools: [MCPTool], _ info: MCPServerInfo, _ instructions: String,
        _ log: @escaping @Sendable (String) -> Void
    ) -> MCPServer {
        MCPServer(
            info: info, instructions: instructions,
            tools: permission == .write ? tools : tools.filter(\.readOnly), log: log)
    }

    func post(body: Data, token: AccessToken, sessionID: String?) async -> Reply {
        let message = JSONValue.parse(body)
        let method = message?["method"]?.stringValue
        let called = message?["params"]?["name"]?.stringValue ?? ""
        if method == "tools/call", token.permission == .read, writeToolNames.contains(called) {
            let name = called
            log("token \(token.name) (read) tried to call \(name)")
            return Reply(
                status: 403,
                body: Self.error(
                    id: message?["id"], code: -32001, message: "This token has only the read permission."))
        }
        if method == "initialize" {
            return await initialize(body: body, token: token)
        }
        let server: MCPServer
        if let sessionID {
            guard let session = await sessions.lookup(sessionID, token: token.name) else {
                return Reply(status: 404, body: Self.error(id: nil, code: -32002, message: "Unknown session."))
            }
            server = session
        } else {
            server = stateless[token.permission]!
        }
        guard let response = await server.handle(line: body) else { return Reply(status: 202, body: nil) }
        return Reply(status: 200, body: response)
    }

    /// Opens a session for a legacy client. The session exists only when the handshake succeeded.
    private func initialize(body: Data, token: AccessToken) async -> Reply {
        let server = Self.makeServer(token.permission, tools, info, instructions, log)
        guard let response = await server.handle(line: body) else { return Reply(status: 202, body: nil) }
        guard JSONValue.parse(response)?["result"] != nil else { return Reply(status: 200, body: response) }
        let id = UUID().uuidString
        await sessions.add(id, server: server, token: token.name)
        return Reply(status: 200, body: response, sessionID: id)
    }

    /// Ends a session; false when the token has no such session.
    func close(sessionID: String, token: AccessToken) async -> Bool {
        await sessions.remove(sessionID, token: token.name)
    }

    static func error(id: JSONValue?, code: Int, message: String) -> Data {
        JSONValue.object([
            "jsonrpc": "2.0", "id": id ?? .null, "error": ["code": .int(code), "message": .string(message)],
        ]).serialized()
    }
}

/// The sessions of legacy clients. Bounded, so a client that never closes its sessions cannot fill the memory:
/// idle sessions expire, and when there are too many the least recently used goes.
actor SessionStore {
    private struct Entry {
        var server: MCPServer
        var token: String
        var lastUsed: Date
    }

    private var entries: [String: Entry] = [:]
    private let limit: Int
    private let idleTimeout: TimeInterval
    private let clock: @Sendable () -> Date

    init(limit: Int = 256, idleTimeout: TimeInterval = 3600, clock: @escaping @Sendable () -> Date = { Date() }) {
        self.limit = limit
        self.idleTimeout = idleTimeout
        self.clock = clock
    }

    var count: Int { entries.count }

    func add(_ id: String, server: MCPServer, token: String) {
        let now = clock()
        entries = entries.filter { now.timeIntervalSince($0.value.lastUsed) < idleTimeout }
        while entries.count >= limit, let oldest = entries.min(by: { $0.value.lastUsed < $1.value.lastUsed })?.key {
            entries[oldest] = nil
        }
        entries[id] = Entry(server: server, token: token, lastUsed: now)
    }

    /// The session of this token; a session of another token is as good as none.
    func lookup(_ id: String, token: String) -> MCPServer? {
        guard var entry = entries[id], entry.token == token else { return nil }
        let now = clock()
        guard now.timeIntervalSince(entry.lastUsed) < idleTimeout else {
            entries[id] = nil
            return nil
        }
        entry.lastUsed = now
        entries[id] = entry
        return entry.server
    }

    func remove(_ id: String, token: String) -> Bool {
        guard let entry = entries[id], entry.token == token else { return false }
        entries[id] = nil
        return true
    }
}

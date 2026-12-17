import Foundation

/// What the bridge sends to the MCP server of the app: one JSON-RPC message in a POST.
public struct BridgeRequest: Sendable, Equatable {
    public var body: Data
    /// The headers of the request, besides the token and the content type the transport adds.
    public var headers: [String: String]
}

/// The answer of the server: the status, the headers (names in lower case) and the body.
public struct BridgeResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

/// The bridge of an agent that speaks MCP over stdio to the MCP server of the app over HTTP (docs/08, "Předání
/// agentům"): a line of JSON in, the same message POSTed to the server, the answer out as a line. The bridge keeps
/// nothing but the id of the session the server gave to `initialize` and the protocol version the two agreed on, and
/// it never reads a note: the vault, the token and every rule stay on the side of the server.
public final class StdioHTTPBridge: @unchecked Sendable {
    public typealias Transport = @Sendable (BridgeRequest) async throws -> BridgeResponse

    private let transport: Transport
    private let lock = NSLock()
    private var sessionID: String?
    private var protocolVersion: String?

    public init(transport: @escaping Transport) {
        self.transport = transport
    }

    /// Answers one line of the agent: the line to write back, or `nil` for a notification and for an answer without
    /// a body. A failed request with an id becomes a JSON-RPC error, so the agent never waits for an answer that
    /// will not come.
    public func handle(line: String) async -> String? {
        let data = Data(line.utf8)
        guard let message = JSONValue.parse(data), message.objectValue != nil else {
            return Self.error(id: .null, code: -32700, text: "Parse error: the message is not a JSON object.")
        }
        let id = message["id"]
        let isInitialize = message["method"]?.stringValue == "initialize"
        var headers = ["Accept": "application/json"]
        lock.withLock {
            if !isInitialize, let sessionID { headers["Mcp-Session-Id"] = sessionID }
            if !isInitialize, let protocolVersion { headers["MCP-Protocol-Version"] = protocolVersion }
        }
        let response: BridgeResponse
        do {
            response = try await transport(BridgeRequest(body: data, headers: headers))
        } catch {
            return Self.error(id: id, code: -32000, text: "Note62 is not reachable: \(error.localizedDescription)")
        }
        guard (200..<300).contains(response.status) else {
            return Self.error(id: id, code: -32000, text: Self.describe(response))
        }
        guard !response.body.isEmpty, let reply = JSONValue.parse(response.body) else { return nil }
        if isInitialize {
            lock.withLock {
                sessionID = response.headers["mcp-session-id"]
                protocolVersion = reply["result"]?["protocolVersion"]?.stringValue
            }
        }
        return reply.serializedString()
    }

    private static func describe(_ response: BridgeResponse) -> String {
        switch response.status {
        case 401: return "Note62 refused the token of this agent session (HTTP 401). Start a new conversation."
        case 503: return "No vault is open in Note62 (HTTP 503)."
        default: return "Note62 answered HTTP \(response.status)."
        }
    }

    private static func error(id: JSONValue?, code: Int, text: String) -> String? {
        // A message without an id is a notification: nobody waits for an answer.
        guard let id else { return nil }
        let reply: JSONValue = [
            "jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": .string(text)],
        ]
        return reply.serializedString()
    }
}

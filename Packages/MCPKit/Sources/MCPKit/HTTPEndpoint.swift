import Foundation

/// An HTTP request as the endpoint sees it: header names are lowercased.
public struct HTTPRequest: Sendable, Equatable {
    public var method: String
    public var target: String
    public var headers: [String: String]
    public var body: Data
    /// The port of the socket that accepted the request (the `Host` header has to name it).
    public var localPort: UInt16

    public init(
        method: String, target: String, headers: [String: String] = [:], body: Data = Data(),
        localPort: UInt16
    ) {
        self.method = method
        self.target = target
        self.headers = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) })
        self.body = body
        self.localPort = localPort
    }

    var path: String { String(target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]) }
}

public struct HTTPResponse: Sendable, Equatable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    static func text(_ status: Int, _ message: String, headers: [String: String] = [:]) -> HTTPResponse {
        var headers = headers
        headers["Content-Type"] = "text/plain; charset=utf-8"
        return HTTPResponse(status: status, headers: headers, body: Data((message + "\n").utf8))
    }
}

/// The MCP side of the local HTTP server (the "Streamable HTTP" transport, docs/13): `POST /mcp` with one
/// JSON-RPC message answers with one JSON message. It has no socket, so tests call ``handle(_:)`` directly.
///
/// Every request has to pass, in this order: the `Host` header names the loopback address and the port of the
/// listener (a web page cannot reach the server through a DNS name it controls), there is no foreign `Origin`,
/// and the `Authorization` header carries the token. Only then the path and the method are looked at, so a
/// caller without the token learns nothing about the server.
///
/// The protocol state of the legacy revisions (`initialize`) belongs to a session: each `initialize` creates its
/// own ``MCPServer`` and answers with an `Mcp-Session-Id`, so two clients never share one handshake. Requests
/// of the modern revision carry everything in `_meta`, have no client identity and are served by a server of
/// their own each, so the request ids (and the running-request limit) of two clients never meet. A cancellation
/// of such a request reaches it only when exactly one running request has that id.
public final class MCPHTTPEndpoint: @unchecked Sendable {
    public typealias ServerFactory = @Sendable () -> MCPServer

    /// The path of the MCP endpoint.
    public static let path = "/mcp"
    static let sessionHeader = "mcp-session-id"
    /// How many legacy sessions are kept; the least recently used one is dropped for a new one.
    static let maxSessions = 16
    /// How many session-less (modern) requests may run at once.
    static let maxStatelessRequests = 16

    private struct Session {
        var server: MCPServer
        var lastUsed: UInt64
    }

    private let lock = NSLock()
    private var token: String?
    private var factory: ServerFactory?
    private var running: [UUID: (server: MCPServer, id: RequestID?)] = [:]
    private var sessions: [String: Session] = [:]
    private var clock: UInt64 = 0

    public init(token: String? = nil, serverFactory: ServerFactory? = nil) {
        self.token = token
        self.factory = serverFactory
    }

    /// Replaces the token; requests with the old one are refused from now on.
    public func setToken(_ token: String?) {
        lock.withLock { self.token = token }
    }

    /// Replaces the servers (another vault is open, or none: `nil`). Open sessions end.
    public func setServerFactory(_ factory: ServerFactory?) {
        let old = lock.withLock { () -> [MCPServer] in
            self.factory = factory
            let servers = Array(sessions.values.map(\.server)) + running.values.map(\.server)
            sessions = [:]
            return servers
        }
        Task { for server in old { await server.cancelAll() } }
    }

    // MARK: Requests

    public func handle(_ request: HTTPRequest) async -> HTTPResponse {
        guard Self.hostIsLoopback(request.headers["host"], port: request.localPort) else {
            return .text(403, "Forbidden: the Host header must be 127.0.0.1 or localhost with the port of the server.")
        }
        if let origin = request.headers["origin"], !Self.originIsLoopback(origin) {
            return .text(403, "Forbidden: requests from web pages are not accepted.")
        }
        let expected = lock.withLock { token }
        guard let expected, let given = Self.bearer(request.headers["authorization"]),
            MCPToken.matches(given, expected)
        else {
            return .text(
                401, "Unauthorized: send the token as 'Authorization: Bearer <token>'.",
                headers: ["WWW-Authenticate": "Bearer realm=\"Note62\""])
        }
        guard request.path == Self.path else { return .text(404, "Not found. The MCP endpoint is \(Self.path).") }
        switch request.method {
        case "POST": return await post(request)
        case "DELETE":
            guard let id = request.headers[Self.sessionHeader] else { return .text(400, "Missing Mcp-Session-Id.") }
            let removed = lock.withLock { sessions.removeValue(forKey: id) }
            if let server = removed?.server { await server.cancelAll() }
            return HTTPResponse(status: removed == nil ? 404 : 204)
        default:
            return .text(405, "Method not allowed. Use POST.", headers: ["Allow": "POST, DELETE"])
        }
    }

    private func post(_ request: HTTPRequest) async -> HTTPResponse {
        let type = request.headers["content-type"]?.lowercased() ?? ""
        guard type.hasPrefix("application/json") else {
            return .text(415, "Unsupported media type. Send application/json.")
        }
        guard !request.body.isEmpty else { return .text(400, "Empty body.") }
        let isInitialize = JSONValue.parse(request.body)?["method"]?.stringValue == "initialize"
        var headers = ["Content-Type": "application/json"]
        let server: MCPServer
        if isInitialize {
            guard let (id, created) = newSession() else { return Self.noVault }
            server = created
            headers["Mcp-Session-Id"] = id
        } else if let id = request.headers[Self.sessionHeader] {
            guard let known = existingSession(id) else {
                return .text(404, "Unknown session. Send 'initialize' again.")
            }
            server = known
        } else {
            return await stateless(request, headers: headers)
        }
        guard let reply = await server.handle(line: request.body) else {
            return HTTPResponse(status: 202, headers: [:])
        }
        return HTTPResponse(status: 200, headers: headers, body: reply)
    }

    /// A request without a session: a server for this request alone, registered while it runs.
    private func stateless(_ request: HTTPRequest, headers: [String: String]) async -> HTTPResponse {
        let message = JSONValue.parse(request.body)
        let id = RequestID(message?["id"])
        if message?["method"]?.stringValue == "notifications/cancelled" {
            // Only an unambiguous target is cancelled; a stray cancellation must not stop another client's call.
            let target = RequestID(message?["params"]?["requestId"])
            let matches = lock.withLock { running.values.filter { $0.id != nil && $0.id == target }.map(\.server) }
            if matches.count == 1 { _ = await matches[0].handle(line: request.body) }
            return HTTPResponse(status: 202, headers: [:])
        }
        let entry = UUID()
        let created: MCPServer? = lock.withLock {
            guard let factory else { return nil }
            guard running.count < Self.maxStatelessRequests else { return nil }
            let server = factory()
            running[entry] = (server, id)
            return server
        }
        guard let server = created else {
            let open = lock.withLock { factory != nil }
            return open
                ? .text(429, "Too many requests are running.", headers: ["Retry-After": "1"]) : Self.noVault
        }
        let reply = await server.handle(line: request.body)
        lock.withLock { running[entry] = nil }
        guard let reply else { return HTTPResponse(status: 202, headers: [:]) }
        return HTTPResponse(status: 200, headers: headers, body: reply)
    }

    private static let noVault = HTTPResponse.text(503, "No vault is open in Note62.", headers: ["Retry-After": "5"])

    private func newSession() -> (String, MCPServer)? {
        lock.withLock {
            guard let factory else { return nil }
            if sessions.count >= Self.maxSessions {
                let oldest = sessions.min { $0.value.lastUsed < $1.value.lastUsed }?.key
                if let oldest { sessions[oldest] = nil }
            }
            clock += 1
            let id = UUID().uuidString
            let server = factory()
            sessions[id] = Session(server: server, lastUsed: clock)
            return (id, server)
        }
    }

    private func existingSession(_ id: String) -> MCPServer? {
        lock.withLock {
            guard var session = sessions[id] else { return nil }
            clock += 1
            session.lastUsed = clock
            sessions[id] = session
            return session.server
        }
    }

    // MARK: Header checks

    static func bearer(_ header: String?) -> String? {
        guard let header else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return nil }
        let value = parts[1].trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }

    /// `127.0.0.1:port` or `localhost:port`, nothing else (not `[::1]`, which the server does not listen on).
    static func hostIsLoopback(_ host: String?, port: UInt16) -> Bool {
        guard let host = host?.lowercased() else { return false }
        return host == "127.0.0.1:\(port)" || host == "localhost:\(port)"
    }

    /// Clients that are not browsers send no `Origin`; a browser sends the origin of the page.
    static func originIsLoopback(_ origin: String) -> Bool {
        guard let components = URLComponents(string: origin), let host = components.host?.lowercased() else {
            return false
        }
        return components.scheme == "http" && (host == "127.0.0.1" || host == "localhost")
    }
}

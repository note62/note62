import Foundation

/// The protocol core of the MCP server: JSON-RPC 2.0 framing, the handshake of both protocol eras (see
/// ``MCPVersion``), `tools/list`, `tools/call`, `ping`, cancellation and errors. It knows nothing about
/// transports: ``StdioTransport`` feeds it lines, tests can call ``handle(line:)`` directly.
///
/// Requests run concurrently (a slow tool does not block `ping` or a cancellation). ``accept(line:)`` registers
/// a request synchronously, so a `notifications/cancelled` that follows it on the wire always finds it.
public actor MCPServer {
    /// What the transport has to do with an incoming line.
    public enum Pending: Sendable {
        /// Nothing to send (a notification, or a response of the client).
        case none
        /// Send this message now.
        case response(Data)
        /// A tool is running; the task gives the message to send when it finishes, or `nil` when the request was
        /// cancelled (a cancelled request gets no response).
        case deferred(Task<Data?, Never>)
    }

    private enum Session {
        case fresh
        /// `initialize` was answered; the connection speaks a legacy revision.
        case legacy(version: String)
    }

    private enum Mode {
        case modern
        case legacy
    }

    private let info: MCPServerInfo
    private let instructions: String?
    private let tools: [String: MCPTool]
    private let toolOrder: [String]
    private let limits: MCPLimits
    private let log: @Sendable (String) -> Void

    private var session = Session.fresh
    private var inflight: [RequestID: Task<Data?, Never>] = [:]
    private var cancelled: Set<RequestID> = []

    public init(
        info: MCPServerInfo, instructions: String? = nil, tools: [MCPTool], limits: MCPLimits = MCPLimits(),
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.info = info
        self.instructions = instructions
        // A tool that comes again replaces the earlier one: a write tool the one that only reads (get_daily_note).
        self.tools = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { _, last in last })
        var names: Set<String> = []
        self.toolOrder = tools.map(\.name).filter { names.insert($0).inserted }
        self.limits = limits
        self.log = log
    }

    // MARK: Entry points

    /// Processes one message and returns the response, if there is one. Waits for a running tool.
    public func handle(line: Data) async -> Data? {
        switch accept(line: line) {
        case .none: return nil
        case .response(let data): return data
        case .deferred(let task): return await task.value
        }
    }

    /// An input line that exceeded ``MCPLimits/maxLineBytes`` and was dropped by the transport.
    public func rejectOversizeLine() -> Data {
        Self.errorMessage(nil, RPCError(code: RPCErrorCode.invalidRequest, message: "Message is too long."))
    }

    /// Cancels every running request (they get no response).
    public func cancelAll() {
        for (id, task) in inflight {
            cancelled.insert(id)
            task.cancel()
        }
    }

    /// Parses one message and starts handling it. It returns without waiting for a tool, but the request is
    /// registered when it returns, in the order of the input.
    public func accept(line: Data) -> Pending {
        // An empty or whitespace-only line (a `\r` left by a CRLF client) is not a message.
        if line.allSatisfy({ $0 == 0x20 || $0 == 0x09 || $0 == 0x0D || $0 == 0x0A }) { return .none }
        guard let json = JSONValue.parse(line) else {
            return .response(Self.errorMessage(nil, RPCError(code: RPCErrorCode.parseError, message: "Parse error.")))
        }
        if case .array = json {
            return .response(
                Self.errorMessage(
                    nil, RPCError(code: RPCErrorCode.invalidRequest, message: "Batch messages are not supported.")))
        }
        guard let object = json.objectValue, object["jsonrpc"]?.stringValue == "2.0" else {
            return .response(
                Self.errorMessage(
                    RequestID(json["id"]),
                    RPCError(code: RPCErrorCode.invalidRequest, message: "Not a JSON-RPC 2.0 message.")))
        }
        guard let method = object["method"]?.stringValue else {
            // A response to a request of ours; the server sends none, so there is nothing to match it with.
            if object["result"] != nil || object["error"] != nil { return .none }
            return .response(
                Self.errorMessage(
                    RequestID(object["id"]),
                    RPCError(code: RPCErrorCode.invalidRequest, message: "The message has no method.")))
        }
        let params = object["params"]
        guard object["id"] != nil else {
            handleNotification(method, params)
            return .none
        }
        guard let id = RequestID(object["id"]) else {
            return .response(
                Self.errorMessage(
                    nil, RPCError(code: RPCErrorCode.invalidRequest, message: "The id must be a string or an integer."))
            )
        }
        if let params, params.objectValue == nil, params != .null {
            return .response(Self.errorMessage(id, .invalidParams("The params must be an object.")))
        }
        let arguments = params?.objectValue ?? [:]
        do {
            return try handleRequest(id: id, method: method, params: arguments)
        } catch let error as RPCError {
            return .response(Self.errorMessage(id, error))
        } catch {
            return .response(
                Self.errorMessage(id, RPCError(code: RPCErrorCode.internalError, message: "Internal error.")))
        }
    }

    // MARK: Requests

    private func handleRequest(id: RequestID, method: String, params: [String: JSONValue]) throws -> Pending {
        if inflight[id] != nil {
            throw RPCError(code: RPCErrorCode.invalidRequest, message: "A request with this id is already running.")
        }
        switch method {
        case "initialize":
            return .response(Self.success(id, try initialize(params), modern: nil, info: info))
        case "ping":
            let era = try? mode(for: params)
            return .response(Self.success(id, .object([:]), modern: era == .modern, info: info))
        case "server/discover":
            guard try mode(for: params) == .modern else { throw methodNotFound(method) }
            return .response(Self.success(id, discover(), modern: true, info: info))
        case "tools/list":
            let modern = try mode(for: params) == .modern
            if let cursor = params["cursor"], cursor != .null {
                // Every tool fits in one page, so the server never hands out a cursor.
                throw RPCError.invalidParams("Invalid cursor.")
            }
            let listing = JSONValue.array(toolOrder.compactMap { tools[$0]?.listing })
            return .response(Self.success(id, ["tools": listing], modern: modern, info: info))
        case "tools/call":
            let modern = try mode(for: params) == .modern
            return try callTool(id: id, params: params, modern: modern)
        default:
            throw methodNotFound(method)
        }
    }

    private func methodNotFound(_ method: String) -> RPCError {
        RPCError(code: RPCErrorCode.methodNotFound, message: "Method not found: \(method)")
    }

    /// Decides which era a request belongs to and checks the per-request metadata of the modern one.
    private func mode(for params: [String: JSONValue]) throws -> Mode {
        if let meta = params["_meta"]?.objectValue, let version = meta[MCPVersion.metaVersionKey] {
            guard let requested = version.stringValue else {
                throw RPCError.invalidParams("'\(MCPVersion.metaVersionKey)' in _meta must be a string.")
            }
            guard requested == MCPVersion.modern else {
                throw RPCError(
                    code: RPCErrorCode.unsupportedProtocolVersion, message: "Unsupported protocol version",
                    data: ["supported": [.string(MCPVersion.modern)], "requested": .string(requested)])
            }
            guard meta[MCPVersion.metaCapabilitiesKey]?.objectValue != nil else {
                throw RPCError.invalidParams("Missing '\(MCPVersion.metaCapabilitiesKey)' in _meta.")
            }
            return .modern
        }
        if case .legacy = session { return .legacy }
        throw RPCError.invalidParams(
            "Missing '\(MCPVersion.metaVersionKey)' in _meta (protocol \(MCPVersion.modern)), "
                + "or send 'initialize' first (protocol \(MCPVersion.newestLegacy)).")
    }

    private func initialize(_ params: [String: JSONValue]) throws -> JSONValue {
        if case .legacy = session {
            throw RPCError(code: RPCErrorCode.invalidRequest, message: "The connection is already initialized.")
        }
        guard let requested = params["protocolVersion"]?.stringValue else {
            throw RPCError.invalidParams("Missing 'protocolVersion'.")
        }
        guard params["capabilities"]?.objectValue != nil, params["clientInfo"]?.objectValue != nil else {
            throw RPCError.invalidParams("Missing 'capabilities' or 'clientInfo'.")
        }
        let negotiated = MCPVersion.legacy.contains(requested) ? requested : MCPVersion.newestLegacy
        session = .legacy(version: negotiated)
        var result: [String: JSONValue] = [
            "protocolVersion": .string(negotiated),
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": info.json,
        ]
        if let instructions { result["instructions"] = .string(instructions) }
        return .object(result)
    }

    private func discover() -> JSONValue {
        var result: [String: JSONValue] = [
            "supportedVersions": [.string(MCPVersion.modern)],
            "capabilities": ["tools": [:]],
        ]
        if let instructions { result["instructions"] = .string(instructions) }
        return .object(result)
    }

    private func callTool(id: RequestID, params: [String: JSONValue], modern: Bool) throws -> Pending {
        guard let name = params["name"]?.stringValue else { throw RPCError.invalidParams("Missing tool 'name'.") }
        var arguments: [String: JSONValue] = [:]
        if let given = params["arguments"], given != .null {
            guard let object = given.objectValue else {
                throw RPCError.invalidParams("The 'arguments' must be an object.")
            }
            arguments = object
        }
        guard let tool = tools[name] else { throw RPCError.invalidParams("Unknown tool: \(name)") }
        guard inflight.count < limits.maxConcurrentRequests else {
            throw RPCError(code: RPCErrorCode.internalError, message: "Too many requests are running.")
        }
        let info = info
        let maxBytes = limits.maxToolOutputBytes
        let log = log
        let task = Task.detached { [self] () -> Data? in
            var result: JSONValue
            do {
                let output = try await tool.handler(ToolArguments(arguments))
                result = Self.toolResult(output, maxBytes: maxBytes)
            } catch let error as ToolError {
                result = Self.toolFailure(error.message)
            } catch is CancellationError {
                result = Self.toolFailure("The request was cancelled.")
            } catch {
                log("tool \(name) failed: \(error)")
                result = Self.toolFailure("The tool failed because of an internal error.")
            }
            let wasCancelled = await finish(id)
            return wasCancelled ? nil : Self.success(id, result, modern: modern, info: info)
        }
        inflight[id] = task
        return .deferred(task)
    }

    private func finish(_ id: RequestID) -> Bool {
        inflight[id] = nil
        return cancelled.remove(id) != nil
    }

    // MARK: Notifications

    private func handleNotification(_ method: String, _ params: JSONValue?) {
        switch method {
        case "notifications/cancelled":
            guard let id = RequestID(params?["requestId"]), let task = inflight[id] else { return }
            cancelled.insert(id)
            task.cancel()
        default:
            // `notifications/initialized` needs no action (the session starts with `initialize`); unknown
            // notifications are ignored, as JSON-RPC requires.
            break
        }
    }

    // MARK: Messages

    private static func toolResult(_ output: ToolOutput, maxBytes: Int) -> JSONValue {
        let text = output.text.serializedString()
        // Without fields only for programs the text is the whole result.
        let size = output.structuredOnly.isEmpty ? 0 : output.structured.serializedString().utf8.count
        guard max(size, text.utf8.count) <= maxBytes else {
            return toolFailure(
                "The result is larger than \(maxBytes) bytes. Ask for less: a smaller 'limit', a narrower 'folder' "
                    + "or a shorter range of lines.")
        }
        return [
            "content": [["type": "text", "text": .string(text)]],
            "structuredContent": output.structured,
            "isError": false,
        ]
    }

    private static func toolFailure(_ message: String) -> JSONValue {
        ["content": [["type": "text", "text": .string(message)]], "isError": true]
    }

    private static func success(_ id: RequestID, _ result: JSONValue, modern: Bool?, info: MCPServerInfo) -> Data {
        var object = result.objectValue ?? [:]
        if modern == true {
            object["resultType"] = "complete"
            var meta = object["_meta"]?.objectValue ?? [:]
            meta[MCPVersion.metaServerInfoKey] = info.json
            object["_meta"] = .object(meta)
        }
        return JSONValue.object(["jsonrpc": "2.0", "id": id.json, "result": .object(object)]).serialized()
    }

    private static func errorMessage(_ id: RequestID?, _ error: RPCError) -> Data {
        var body: [String: JSONValue] = ["code": .int(error.code), "message": .string(error.message)]
        if let data = error.data { body["data"] = data }
        return JSONValue.object(["jsonrpc": "2.0", "id": id?.json ?? .null, "error": .object(body)]).serialized()
    }
}

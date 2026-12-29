import Foundation

/// Protocol revisions of MCP this server speaks (https://modelcontextprotocol.io/specification).
///
/// - `modern` (2026-07-28, the current revision): stateless, there is no handshake. Every request carries the
///   protocol version and the client capabilities in `params._meta`; `server/discover` describes the server.
/// - `legacy` (2025-11-25 and 2025-06-18): the session starts with `initialize` and `notifications/initialized`.
///
/// The server is "dual-era" (see "Versioning and Compatibility" of the specification): a request with the
/// per-request metadata is served as modern, `initialize` opens a legacy session on the connection.
public enum MCPVersion {
    public static let modern = "2026-07-28"
    public static let legacy = ["2025-11-25", "2025-06-18"]
    /// The legacy revision the server answers with when the client asks for one it does not know.
    public static var newestLegacy: String { legacy[0] }

    static let metaVersionKey = "io.modelcontextprotocol/protocolVersion"
    static let metaCapabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    static let metaServerInfoKey = "io.modelcontextprotocol/serverInfo"
}

/// JSON-RPC error codes used by the server.
public enum RPCErrorCode {
    public static let parseError = -32700
    public static let invalidRequest = -32600
    public static let methodNotFound = -32601
    public static let invalidParams = -32602
    public static let internalError = -32603
    /// `UnsupportedProtocolVersion` of the modern revision.
    public static let unsupportedProtocolVersion = -32022
}

/// A JSON-RPC error that becomes an error response.
public struct RPCError: Error, Sendable, Hashable {
    public var code: Int
    public var message: String
    public var data: JSONValue?

    public init(code: Int, message: String, data: JSONValue? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    static func invalidParams(_ message: String) -> RPCError {
        RPCError(code: RPCErrorCode.invalidParams, message: message)
    }
}

/// The `id` of a request: a string or an integer (never null in MCP).
public enum RequestID: Sendable, Hashable {
    case int(Int)
    case string(String)

    init?(_ value: JSONValue?) {
        switch value {
        case .int(let number)?: self = .int(number)
        case .string(let text)?: self = .string(text)
        default: return nil
        }
    }

    var json: JSONValue {
        switch self {
        case .int(let number): .int(number)
        case .string(let text): .string(text)
        }
    }
}

/// Name and version the server reports about itself.
public struct MCPServerInfo: Sendable, Hashable {
    /// The version of the tools as an interface for programs (docs/08, "Interface for programs"). It goes up when a
    /// change would break a client: a field or an argument is removed, renamed or gets another type or meaning.
    public static let interfaceVersion = 1

    public var name: String
    public var title: String?
    public var version: String

    public init(name: String, title: String? = nil, version: String) {
        self.name = name
        self.title = title
        self.version = version
    }

    var json: JSONValue {
        var object: [String: JSONValue] = [
            "name": .string(name), "version": .string(version), "interfaceVersion": .int(Self.interfaceVersion),
        ]
        if let title { object["title"] = .string(title) }
        return .object(object)
    }
}

/// Size limits of the server. The defaults suit an agent that reads the output: big enough for a useful page,
/// small enough not to flood its context.
public struct MCPLimits: Sendable, Hashable {
    /// The longest accepted input line, in bytes. A longer line is dropped with a JSON-RPC error.
    public var maxLineBytes = 1_048_576
    /// The largest tool result (serialized JSON), in bytes. A bigger one is replaced by an error that asks the
    /// caller to narrow the request.
    public var maxToolOutputBytes = 262_144
    /// How many requests may run at once; further ones are answered with an error.
    public var maxConcurrentRequests = 16

    public init() {}
}

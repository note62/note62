import Foundation

/// Errors of the ACP client.
public enum ACPError: Error, Equatable, Sendable, CustomStringConvertible {
    /// The connection to the agent ended or failed (the agent exited, the pipe broke, the connection was closed).
    case disconnected(String)
    /// The agent answered a request with a JSON-RPC error (or the client answers the agent with one).
    case rpc(code: Int, message: String, data: JSONValue? = nil)
    /// A message did not follow JSON-RPC or ACP.
    case malformed(String)
    /// The agent speaks another major version of the protocol.
    case versionMismatch(agent: Int, client: Int)
    /// `initialize` has not completed.
    case notInitialized
    /// `initialize` was called twice.
    case alreadyInitialized
    case unknownSession(String)
    /// The previous prompt of the session is still running.
    case promptInProgress
    /// The agent does not support something the client was asked to use (a transport of an MCP server).
    case unsupported(String)
    /// A line of the stream is longer than the limit.
    case lineTooLong(Int)
    /// The agent process could not be started.
    case launchFailed(String)
    /// The message carries an image and the agent did not announce `promptCapabilities.image`.
    case imagesNotSupported

    public var description: String {
        switch self {
        case .disconnected(let reason): "The agent is disconnected: \(reason)"
        case .rpc(let code, let message, _): "Agent error \(code): \(message)"
        case .malformed(let message): "Malformed message: \(message)"
        case .versionMismatch(let agent, let client):
            "The agent speaks ACP version \(agent), the client version \(client)."
        case .notInitialized: "The connection is not initialized."
        case .alreadyInitialized: "The connection is already initialized."
        case .unknownSession(let id): "Unknown session \(id)."
        case .promptInProgress: "The previous prompt is still running."
        case .unsupported(let what): "Not supported by the agent: \(what)"
        case .lineTooLong(let limit): "A message is longer than \(Int64(limit).formatted(.byteCount(style: .binary)))."
        case .launchFailed(let message): "The agent could not be started: \(message)"
        case .imagesNotSupported: "The agent does not accept images."
        }
    }
}

/// JSON-RPC 2.0 and ACP error codes (agentclientprotocol.com, `ErrorCode`).
public enum ACPErrorCode {
    public static let parseError = -32700
    public static let invalidRequest = -32600
    public static let methodNotFound = -32601
    public static let invalidParams = -32602
    public static let internalError = -32603
    public static let resourceNotFound = -32002
    public static let requestCancelled = -32800
}

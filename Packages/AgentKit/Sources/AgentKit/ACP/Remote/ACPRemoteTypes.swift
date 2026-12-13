import Foundation

/// Why the server did not let the client in. Never retried: the token has to change first.
public enum ACPRemoteAuthFailure: Sendable, Equatable, CustomStringConvertible {
    /// No token is stored for the agent.
    case missingToken
    /// The stored token cannot be sent in a header.
    case invalidToken
    /// The server refused the token: `401` (unknown or expired) or `403` (no right to this agent).
    case rejected(status: Int)

    public var description: String {
        switch self {
        case .missingToken: "No token is set for this agent."
        case .invalidToken: "The token contains characters that cannot be sent."
        case .rejected(let status): "The server refused the token (\(status))."
        }
    }
}

/// Why a connection was not made or ended. The client tries again after a pause.
public enum ACPRemoteFailure: Sendable, Equatable, CustomStringConvertible {
    /// The server cannot be reached (no network, DNS, TLS, refused connection).
    case unreachable
    /// The server answered the upgrade with another status than `101` (`404` wrong address, `429`, `502`…).
    case rejected(status: Int)
    /// The server closed the connection (a clean close or a code of the protocol).
    case closed(code: Int?)
    /// The server did not say hello in time.
    case noGreeting
    /// The server speaks another version of the protocol.
    case unsupportedProtocol
    /// The server broke the rules of the protocol (a message that is too long, too many unusable frames).
    case protocolViolation
    /// The connection stopped answering (no pong) or broke.
    case connectionLost

    public var description: String {
        switch self {
        case .unreachable: "The server cannot be reached."
        case .rejected(let status): "The server refused the connection (\(status))."
        case .closed(let code): "The server closed the connection\(code.map { " (\($0))" } ?? "")."
        case .noGreeting: "The server did not answer in time."
        case .unsupportedProtocol: "The server speaks another version of the protocol."
        case .protocolViolation: "The server sent something the client does not accept."
        case .connectionLost: "The connection was lost."
        }
    }
}

/// The state of the link to a remote agent, for the panel and for the settings.
public enum ACPRemoteState: Sendable, Equatable {
    /// Not connecting (not asked for yet, or the last connection was ended by the application).
    case idle
    /// Connecting; `attempt` counts the tries since the last working connection.
    case connecting(attempt: Int)
    /// The server said hello: the channel is open.
    case connected
    /// The server refused the token. The client does not try again until `open()` is called.
    case authenticationFailed(ACPRemoteAuthFailure)
    /// The connection is down; the next try is in `retryIn` seconds.
    case reconnecting(attempt: Int, retryIn: TimeInterval, reason: ACPRemoteFailure)
    /// The link was closed for good.
    case ended
}

/// What a socket throws. The real socket maps the answer of the server to these; nothing here holds a credential.
public enum ACPRemoteSocketError: Error, Equatable, Sendable {
    /// The server answered the upgrade with this status.
    case handshakeRejected(status: Int)
    /// The server closed the connection with this WebSocket close code.
    case closed(code: Int?)
    /// Anything else: the connection could not be made or broke.
    case failed
}

/// What the link and the dialer throw.
public enum ACPRemoteLinkError: Error, Equatable, Sendable, CustomStringConvertible {
    case authenticationFailed(ACPRemoteAuthFailure)
    case failed(ACPRemoteFailure)
    /// The link was closed.
    case ended

    public var description: String {
        switch self {
        case .authenticationFailed(let reason): reason.description
        case .failed(let reason): reason.description
        case .ended: "The link to the agent was closed."
        }
    }
}

/// Close codes of the protocol (docs/08). Codes from 4000 are free for applications.
public enum ACPRemoteCloseCode {
    public static let normal = 1_000
    public static let goingAway = 1_001
    public static let policyViolation = 1_008
    public static let messageTooBig = 1_009
    /// The token is unknown, expired or revoked (like `401`).
    public static let unauthorized = 4_401
    /// The token has no right to this vault or agent (like `403`).
    public static let forbidden = 4_403
}

/// The options of a link and its transports.
public struct ACPRemoteOptions: Sendable {
    /// A message (a WebSocket text frame) longer than this many bytes ends the connection.
    public var maxMessageBytes = 16 * 1_048_576
    /// A ping is sent this often; a connection that does not answer is dropped.
    public var pingInterval: TimeInterval = 30
    /// The server has to say hello within this time of the upgrade.
    public var helloTimeout: TimeInterval = 10
    /// The pause before a new try: this many seconds, doubled after each failure up to `backoffMax`.
    public var backoffBase: TimeInterval = 1
    public var backoffMax: TimeInterval = 120
    /// A connection that lived this long ends the series of failures.
    public var stableAfter: TimeInterval = 30
    /// More frames than this that carry nothing usable (binary, empty) end the connection.
    public var maxIgnoredFrames = 100

    public init() {}
}

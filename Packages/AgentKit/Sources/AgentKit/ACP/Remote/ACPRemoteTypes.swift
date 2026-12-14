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
    /// The server does not enforce the permission level or the excluded folders (`hello` does not say it does).
    case missingCapabilities

    /// Trying again would not help: the client and the server do not fit, or the address is wrong.
    public var isPermanent: Bool {
        switch self {
        case .unsupportedProtocol, .missingCapabilities, .rejected(status: 404), .rejected(status: 426): true
        // A redirect is not followed (the token would go elsewhere), so trying again gets the same answer.
        case .rejected(let status) where (300..<400).contains(status): true
        default: false
        }
    }

    public var description: String {
        switch self {
        case .unreachable: "The server cannot be reached."
        case .rejected(let status): "The server refused the connection (\(status))."
        case .closed(let code): "The server closed the connection\(code.map { " (\($0))" } ?? "")."
        case .noGreeting: "The server did not answer in time."
        case .unsupportedProtocol: "The server speaks another version of the protocol."
        case .protocolViolation: "The server sent something the client does not accept."
        case .connectionLost: "The connection was lost."
        case .missingCapabilities: "The server cannot enforce the permission level and the excluded folders."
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
    /// The connection ended and nobody asked for a new one; the next `open()` connects (nothing is tried by itself).
    case disconnected(ACPRemoteFailure)
    /// The server and the client do not fit (or the address is wrong): not tried again until `open()` is called.
    case failed(ACPRemoteFailure)
    /// The link was closed for good.
    case ended
}

/// What the client lets the agent do on the server: the permission level of the settings and the folders excluded
/// from agents. Both go to the server in the first message after its hello, and the server must enforce them
/// (docs/08, "Vzdálení agenti"); a server that does not say it can is not used.
public struct ACPRemotePolicy: Sendable, Equatable {
    public var permission: ACPRemotePermission
    public var excludedFolders: [String]

    public init(permission: ACPRemotePermission = .read, excludedFolders: [String] = []) {
        self.permission = permission
        self.excludedFolders = excludedFolders
    }
}

/// The permission level the server gets (docs/08, "Vzdálení agenti"); the client sends `drafts` whatever the access is.
public enum ACPRemotePermission: String, Sendable, Equatable, CaseIterable {
    case read
    case drafts
    case write
}

/// A write of the remote agent that did not go into the vault because the vault changed meanwhile (the `conflict`
/// event of the server, docs/08 and docs/13). The server sends it at the end of the turn, before the response to the
/// prompt, so it does not wait for the synchronization.
public struct ACPRemoteConflict: Sendable, Equatable {
    /// The note the agent changed or deleted (a path in the vault).
    public var path: String
    /// Where the agent's version is saved next to the note when the session ends; `nil` when the agent deleted the
    /// note (nothing is saved) or the server found no free name.
    public var copy: String?
    /// The agent deleted the note rather than changed it (`deleted` of the event); without it a missing `copy` says
    /// nothing about what the agent did.
    public var deleted: Bool

    public init(path: String, copy: String? = nil, deleted: Bool = false) {
        self.path = path
        self.copy = copy
        self.deleted = deleted
    }

    /// The events a client asks the server to send (`events` of `configure`).
    static let eventName = "conflict"
    static let maxBytes = 16_384

    /// The conflict an event message holds, `nil` for any other message (also for an event of another name or one
    /// that is not well formed: those are not passed on to the agent connection either, see ``isEvent(_:)``).
    static func parse(_ data: Data) -> ACPRemoteConflict? {
        guard data.count <= maxBytes, let value = JSONValue.parse(data), value["event"]?.stringValue == eventName,
            let path = value["path"]?.stringValue, !path.isEmpty
        else { return nil }
        let copy = value["copy"]?.stringValue
        let deleted = value["deleted"]?.boolValue ?? false
        return ACPRemoteConflict(path: path, copy: (copy?.isEmpty ?? true) ? nil : copy, deleted: deleted)
    }

    /// Whether the message is an event of the server (an object with `event` and without `method`) rather than a message
    /// of the agent; a JSON-RPC message never has a top-level `event`.
    static func isEvent(_ data: Data) -> Bool {
        // The cheap look first: most messages are not events, and none of them is parsed twice for nothing.
        guard data.count <= maxBytes, data.range(of: Data(#""event""#.utf8)) != nil,
            let value = JSONValue.parse(data), value.objectValue != nil
        else { return false }
        return value["event"]?.stringValue != nil && value["method"] == nil
    }
}

/// What the server said in its hello.
public struct ACPRemoteServerInfo: Sendable, Equatable {
    public var protocolVersion: Int
    /// The server runs the agent according to the permission level it is sent (`read` means read only).
    public var enforcesPermission: Bool
    /// The server keeps the folders it is sent out of the files the agent sees.
    public var enforcesExcludedFolders: Bool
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

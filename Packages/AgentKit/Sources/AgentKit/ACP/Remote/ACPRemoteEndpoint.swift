import Foundation

/// Why an address of a remote agent is refused (docs/08, "Vzdálení agenti").
public enum ACPRemoteAddressError: Error, Equatable, Sendable, CustomStringConvertible {
    case empty
    case malformed
    case unsupportedScheme(String)
    /// `ws://` or `http://` to a host that is not this computer: the token would travel in the clear.
    case insecure
    /// `user:password@host`: credentials never go in the address.
    case hasCredentials
    /// `?token=…`: nothing goes in the query.
    case hasQuery
    case hasFragment
    case missingHost
    case invalidAgentID

    public var description: String {
        switch self {
        case .empty: "The address is empty."
        case .malformed: "The address is not valid."
        case .unsupportedScheme(let scheme): "The scheme \(scheme) is not supported (use wss)."
        case .insecure: "An unencrypted connection (ws, http) is allowed only to this computer."
        case .hasCredentials: "The address must not contain a user name or a password."
        case .hasQuery: "The address must not contain a query."
        case .hasFragment: "The address must not contain a fragment."
        case .missingHost: "The address has no host."
        case .invalidAgentID: "The agent name may have letters, digits, dot, dash and underscore only."
        }
    }
}

/// A WebSocket request: the address and the headers. The headers hold the token, so the description (and the debug
/// description) show only how many there are.
public struct ACPRemoteRequest: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var url: URL
    public var headers: [String: String]

    public init(url: URL, headers: [String: String] = [:]) {
        self.url = url
        self.headers = headers
    }

    public var description: String { "ACPRemoteRequest(\(url.absoluteString), headers: \(headers.count))" }
    public var debugDescription: String { description }
}

/// Where a remote ACP agent is: a `wss://` address (`ws://` only to this computer, for development and tests) and
/// optionally the name of the agent the server should start. The token is not part of it, it goes in a header.
public struct ACPRemoteEndpoint: Sendable, Equatable, CustomStringConvertible {
    public static let maxAddressLength = 2_048
    /// The version of the protocol between the client and the server (`X-Note62-ACP`).
    public static let protocolVersion = 2

    public let url: URL
    /// The agent the server starts (`X-Note62-Agent`); `nil` is the default one of the server.
    public let agentID: String?

    /// - Parameter address: `wss://host[:port][/path]`; `https://` means `wss://`, and an address without a scheme is
    ///   taken as `wss://`. `ws://` and `http://` are accepted for `localhost` and other loopback addresses only.
    public init(address: String, agentID: String? = nil) throws {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ACPRemoteAddressError.empty }
        guard trimmed.count <= Self.maxAddressLength,
            trimmed.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
        else { throw ACPRemoteAddressError.malformed }
        let text = trimmed.contains("://") ? trimmed : "wss://" + trimmed
        guard var components = URLComponents(string: text), let scheme = components.scheme?.lowercased() else {
            throw ACPRemoteAddressError.malformed
        }
        guard components.user == nil, components.password == nil else { throw ACPRemoteAddressError.hasCredentials }
        guard components.query == nil else { throw ACPRemoteAddressError.hasQuery }
        guard components.fragment == nil else { throw ACPRemoteAddressError.hasFragment }
        guard let host = components.host, !host.isEmpty else { throw ACPRemoteAddressError.missingHost }
        // A percent sign in the host (an encoded name, an IPv6 zone) hides where the token would go, and a host
        // outside ASCII (an IDN) has an origin that depends on how it is spelled.
        guard Self.isPlainHost(host, encoded: components.percentEncodedHost) else {
            throw ACPRemoteAddressError.malformed
        }
        switch scheme {
        case "wss", "https":
            components.scheme = "wss"
        case "ws", "http":
            guard Self.isLoopback(host) else { throw ACPRemoteAddressError.insecure }
            components.scheme = "ws"
        default:
            throw ACPRemoteAddressError.unsupportedScheme(scheme)
        }
        guard let url = components.url else { throw ACPRemoteAddressError.malformed }
        self.url = url
        let name = agentID?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, !name.isEmpty {
            guard Self.isValidAgentID(name) else { throw ACPRemoteAddressError.invalidAgentID }
            self.agentID = name
        } else {
            self.agentID = nil
        }
    }

    private static func isPlainHost(_ host: String, encoded: String?) -> Bool {
        !host.contains("%") && encoded?.contains("%") != true && host.allSatisfy(\.isASCII)
    }

    public var description: String { "ACPRemoteEndpoint(\(url.absoluteString))" }

    /// Whether the address is `localhost`, `127.x.y.z` or `::1`.
    public static func isLoopback(_ host: String) -> Bool {
        var name = host.lowercased()
        if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        if name == "localhost" || name == "::1" { return true }
        let octets = name.split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets[0] == "127" else { return false }
        return octets.allSatisfy { part in
            part.count <= 3 && !part.isEmpty && part.allSatisfy { $0.isASCII && $0.isNumber } && Int(part)! <= 255
        }
    }

    public static func isValidAgentID(_ name: String) -> Bool {
        (1...64).contains(name.count)
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_") }
    }

    /// A token a header can carry: visible ASCII only, no space or line break (nothing can be injected), and not
    /// unreasonably long.
    public static func isValidToken(_ token: String) -> Bool {
        (1...4_096).contains(token.utf8.count) && token.utf8.allSatisfy { (0x21...0x7E).contains($0) }
    }

    /// `scheme://host:port` of the address: the place a token belongs to.
    public var origin: String {
        let scheme = url.scheme ?? "wss"
        let port = url.port ?? (scheme == "ws" ? 80 : 443)
        return "\(scheme)://\((url.host ?? "").lowercased()):\(port)"
    }

    /// The request with the headers of the protocol: `Authorization: Bearer <token>`, `X-Note62-ACP`, and
    /// `X-Note62-Agent` when an agent was named. The token is only in the header, never in the address.
    public func request(token: String) -> ACPRemoteRequest {
        var headers = ["Authorization": "Bearer \(token)", "X-Note62-ACP": String(Self.protocolVersion)]
        if let agentID { headers["X-Note62-Agent"] = agentID }
        return ACPRemoteRequest(url: url, headers: headers)
    }
}

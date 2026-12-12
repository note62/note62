import Foundation

/// Extra HTTP headers of an account, for an access gateway (a reverse proxy that wants its own header before it lets
/// a request through). The names belong to the account configuration, the values are secrets and live in the
/// Keychain (`docs/06-sync.md`). A gateway header can never take the place of a header the protocol needs, so a
/// name like `Authorization` or `Host` is refused, and the values never appear in a description, a log or an error.
public enum CustomHeaders {
    /// At most this many headers per account.
    public static let maximumCount = 8
    static let maximumNameLength = 64
    static let maximumValueLength = 4096

    public enum Problem: Error, Equatable, Sendable {
        case emptyName
        /// Not a valid header name (the characters of an HTTP token only).
        case invalidName(String)
        /// A header of the protocol or of the connection, which a gateway header must not replace.
        case forbiddenName(String)
        case duplicateName(String)
        /// Empty, too long or with a line break or another control character. Carries the name, never the value.
        case invalidValue(String)
        case tooMany
    }

    /// Names (lowercase) that are never taken from the account: the credentials, the framing of the message, the
    /// conditions and the other headers the WebDAV requests and the WebSocket handshake set themselves.
    private static let forbidden: Set<String> = [
        "authorization", "proxy-authorization", "host", "content-length", "content-type", "content-encoding",
        "transfer-encoding", "connection", "keep-alive", "upgrade", "te", "trailer", "expect", "if-match",
        "if-none-match", "if-modified-since", "if-unmodified-since", "if-range", "range", "depth", "destination",
        "overwrite", "lock-token", "origin", "if", "timeout", "forwarded", "x-http-method-override", "x-http-method",
        "x-method-override",
    ]

    /// Whether the name is one a gateway header must not use (case does not matter).
    public static func isForbidden(_ name: String) -> Bool {
        let lowercased = name.lowercased()
        return forbidden.contains(lowercased) || lowercased.hasPrefix("sec-websocket-")
            || lowercased.hasPrefix("proxy-") || lowercased.hasPrefix("x-forwarded-")
    }

    /// Checks a name (and a value when given). The name is trimmed by the caller.
    public static func validate(name: String, value: String? = nil) throws {
        guard !name.isEmpty else { throw Problem.emptyName }
        guard name.utf8.count <= maximumNameLength, name.unicodeScalars.allSatisfy(Self.isTokenCharacter) else {
            throw Problem.invalidName(String(name.prefix(maximumNameLength)))
        }
        guard !isForbidden(name) else { throw Problem.forbiddenName(name) }
        if let value {
            guard !value.isEmpty, value.utf8.count <= maximumValueLength,
                value.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F })
            else { throw Problem.invalidValue(name) }
        }
    }

    /// Checks a whole set of names (the account), also against each other.
    public static func validate(names: [String]) throws {
        guard names.count <= maximumCount else { throw Problem.tooMany }
        var seen: Set<String> = []
        for name in names {
            try validate(name: name)
            guard seen.insert(name.lowercased()).inserted else { throw Problem.duplicateName(name) }
        }
    }

    /// The headers that may be sent: what does not pass ``validate(name:value:)`` is dropped (a defense for headers
    /// that came from a file, the checks of the settings come first).
    static func sendable(_ headers: [String: String]) -> [String: String] {
        headers.filter { (try? validate(name: $0.key, value: $0.value)) != nil }
    }

    private static func isTokenCharacter(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.isASCII else { return false }
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9": return true
        case "!", "#", "$", "%", "&", "'", "*", "+", "-", ".", "^", "_", "`", "|", "~": return true
        default: return false
        }
    }
}

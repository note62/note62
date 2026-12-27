import Foundation

/// Comparison of secrets that takes the same time wherever they differ.
enum ConstantTime {
    static func equal(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        var difference = a.count ^ b.count
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            difference |= Int(x ^ y)
        }
        return difference == 0
    }
}

/// Finds the token a request carries. Every configured secret is compared, so the time does not tell which
/// one (or how much of one) was right.
struct TokenAuthenticator: Sendable {
    let tokens: [AccessToken]

    /// The token of an `Authorization: Bearer <secret>` header (and, with `allowBasic`, of `Basic`, where the
    /// password is the secret and the user name is ignored: WebDAV clients ask people for both).
    func authenticate(authorization header: String?, allowBasic: Bool = false) -> AccessToken? {
        guard let secret = Self.secret(in: header, allowBasic: allowBasic) else { return nil }
        var found: AccessToken?
        for token in tokens where token.matches(secret) { found = token }
        return found
    }

    /// The secret an `Authorization` header carries: the bearer token, or with `allowBasic` the password of Basic.
    static func secret(in header: String?, allowBasic: Bool = false) -> String? {
        guard let header else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        let scheme = parts[0].lowercased()
        if scheme == "bearer" {
            return parts[1].trimmingCharacters(in: .whitespaces)
        } else if allowBasic, scheme == "basic" {
            guard let data = Data(base64Encoded: parts[1].trimmingCharacters(in: .whitespaces)),
                let text = String(data: data, encoding: .utf8), let colon = text.firstIndex(of: ":")
            else { return nil }
            return String(text[text.index(after: colon)...])
        }
        return nil
    }
}

/// A path as the log may show it: the secret of a calendar feed (`/ical/<secret>/tasks.ics`) is in the address, so it
/// is replaced by a placeholder wherever a path goes into a log. It is found by the routing (the secret is the second
/// of the last three segments of an iCal address), not by looking for the word `ical`, which could be a prefix of the
/// address or a spelling of it (`/%69cal/`).
enum LogPath {
    static func redacted(_ path: String, route: NoteServer.Route, kind: EndpointKind) -> String {
        var segments = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if kind == .ical, segments.count >= route.rest.count, route.rest.count == 3 {
            segments[segments.count - 2] = "<redacted>"
        }
        // The key of an upload link is the last segment.
        if kind == .upload, route.rest.count == 2, !segments.isEmpty { segments[segments.count - 1] = "<redacted>" }
        return "/" + segments.joined(separator: "/")
    }
}

/// A browser must not be able to talk to the server of someone else's machine (DNS rebinding; the Streamable
/// HTTP transport requires the check). A request without `Origin` (every agent and command line client) is
/// let through; one with it must come from the host it was sent to or from a configured origin.
func originAllowed(origin: String?, host: String?, allowed: [String]) -> Bool {
    guard let origin else { return true }
    if allowed.contains(origin) { return true }
    guard let url = URL(string: origin), let originHost = url.host else { return false }
    let authority = url.port.map { "\(originHost):\($0)" } ?? originHost
    guard let host else { return false }
    return host.lowercased() == authority.lowercased()
}

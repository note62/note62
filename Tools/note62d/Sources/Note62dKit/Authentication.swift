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
        guard let header else { return nil }
        let parts = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2 else { return nil }
        let scheme = parts[0].lowercased()
        let secret: String
        if scheme == "bearer" {
            secret = parts[1].trimmingCharacters(in: .whitespaces)
        } else if allowBasic, scheme == "basic" {
            guard let data = Data(base64Encoded: parts[1].trimmingCharacters(in: .whitespaces)),
                let text = String(data: data, encoding: .utf8), let colon = text.firstIndex(of: ":")
            else { return nil }
            secret = String(text[text.index(after: colon)...])
        } else {
            return nil
        }
        var found: AccessToken?
        for token in tokens where ConstantTime.equal(token.secret, secret) { found = token }
        return found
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

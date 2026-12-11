import Foundation

/// How the adapter authenticates. The secret never appears in `description`, logs or error messages.
public enum WebDAVCredential: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// User name and password (or app password), HTTP Basic.
    case basic(user: String, password: String)
    /// Bearer token (tokens of `note62d`, OAuth access tokens).
    case bearer(token: String)

    /// Value of the `Authorization` header.
    var headerValue: String {
        switch self {
        case .basic(let user, let password):
            return "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
        case .bearer(let token):
            return "Bearer " + token
        }
    }

    public var description: String {
        switch self {
        case .basic(let user, _): return "WebDAVCredential.basic(user: \(user), password: <redacted>)"
        case .bearer: return "WebDAVCredential.bearer(token: <redacted>)"
        }
    }

    public var debugDescription: String { description }
}

/// Source of credentials, asked before every request, so a rotated password or token is picked up without
/// rebuilding the adapter. The app implements it over the Keychain (this package does not touch the Keychain).
public protocol WebDAVCredentialProvider: Sendable {
    /// The credential, or `nil` for a server without authentication.
    func credential() async throws -> WebDAVCredential?
}

/// A fixed credential, for tests and for short-lived use (the account setup probe).
public struct StaticCredentialProvider: WebDAVCredentialProvider {
    private let value: WebDAVCredential?

    public init(_ value: WebDAVCredential?) {
        self.value = value
    }

    public func credential() async throws -> WebDAVCredential? { value }
}

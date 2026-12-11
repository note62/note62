import Foundation

/// Access key of an S3 account. The secret never appears in `description`, logs or error messages.
public struct S3Credential: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var accessKeyID: String
    public var secretAccessKey: String
    /// Temporary credentials (STS) come with a session token, sent as `x-amz-security-token`.
    public var sessionToken: String?

    public init(accessKeyID: String, secretAccessKey: String, sessionToken: String? = nil) {
        self.accessKeyID = accessKeyID
        self.secretAccessKey = secretAccessKey
        self.sessionToken = sessionToken
    }

    public var description: String {
        "S3Credential(accessKeyID: \(accessKeyID), secretAccessKey: <redacted>, sessionToken: <redacted>)"
    }

    public var debugDescription: String { description }
}

/// Source of credentials, asked before every request, so rotated keys are picked up without rebuilding the
/// adapter. The app implements it over the Keychain (this package does not touch the Keychain); same idea as
/// ``WebDAVCredentialProvider``.
public protocol S3CredentialProvider: Sendable {
    /// The credential, or `nil` for anonymous access (a public bucket; requests are then not signed).
    func credential() async throws -> S3Credential?
}

/// A fixed credential, for tests and for short-lived use (the account setup probe).
public struct StaticS3CredentialProvider: S3CredentialProvider {
    private let value: S3Credential?

    public init(_ value: S3Credential?) {
        self.value = value
    }

    public func credential() async throws -> S3Credential? { value }
}

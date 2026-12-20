import Foundation

/// Measured behavior of one S3 service (result of ``S3Adapter/probe(configuration:credentials:transport:now:)``),
/// saved with the account and shown in settings. See ADR 0006 for what was measured.
public struct S3ServerProfile: Codable, Sendable, Equatable {
    /// Objects have an ETag and it changes when the content is rewritten.
    public var usableETags = false
    /// `PutObject` with a wrong `If-Match` answers 412, with the right one it writes.
    public var conditionalMatch = false
    /// `PutObject` with `If-None-Match: *` on an existing object answers 412.
    public var conditionalCreate = false
    /// `DeleteObject` with a wrong `If-Match` answers 412 and keeps the object (AWS S3 since 2025). Without it the
    /// adapter looks at the object first (`HeadObject`), which leaves a short window.
    public var conditionalDelete = false
    /// `CopyObject` with `If-None-Match: *` does not overwrite. Without it a move checks the destination first.
    public var conditionalCopy = false
    /// The `Server` header of the service (informational).
    public var server = ""

    public init() {}

    /// Full protection against concurrent writes: both conditions of `PutObject` work and versions are ETags.
    public var protectsConcurrentWrites: Bool { usableETags && conditionalMatch && conditionalCreate }

    /// Limited mode: the engine checks the remote version with `stat` before every overwrite; the window between
    /// the check and the write remains.
    public var isLimited: Bool { !protectsConcurrentWrites }

    /// Text for settings ("ochrana proti souběžným zápisům"): `yes`, `partial` or `no`.
    public enum Protection: String, Sendable { case yes, partial, no }

    public var protection: Protection {
        if protectsConcurrentWrites { return .yes }
        return conditionalMatch || conditionalCreate ? .partial : .no
    }

    var capabilities: SyncCapabilities {
        protectsConcurrentWrites ? [.serverSideMove, .conditionalWrite, .folders] : [.serverSideMove, .folders]
    }
}

extension S3Adapter {
    /// Tries the service with two temporary objects in a folder inside the vault prefix and removes them again.
    /// Needs about 15 requests. Throws when the bucket does not exist or the account may not write.
    public static func probe(
        configuration: S3Configuration, credentials: any S3CredentialProvider,
        transport: any WebDAVTransport = URLSessionTransport(), now: @escaping @Sendable () -> Date = { Date() }
    ) async throws -> S3ServerProfile {
        let session = S3Session(configuration: configuration, credentials: credentials, transport: transport, now: now)
        let folder = ".note62-probe-" + UUID().uuidString.lowercased()
        let first = session.key(folder + "/a.txt")
        let second = session.key(folder + "/b.txt")
        var profile = S3ServerProfile()
        do {
            try await measure(session: session, first: first, second: second, into: &profile)
        } catch {
            _ = try? await session.send("DELETE", key: first)
            _ = try? await session.send("DELETE", key: second)
            throw error
        }
        _ = try? await session.send("DELETE", key: first)
        _ = try? await session.send("DELETE", key: second)
        return profile
    }

    private static func measure(
        session: S3Session, first: String, second: String, into profile: inout S3ServerProfile
    ) async throws {
        func put(_ key: String, _ text: String, _ headers: [String: String] = [:]) async throws -> WebDAVResponse {
            try await session.send("PUT", key: key, headers: headers, body: Data(text.utf8))
        }
        func etag(_ key: String) async throws -> String? {
            let response = try await session.send("HEAD", key: key)
            return response.status == 200 ? response.headers["etag"] : nil
        }
        func succeeded(_ response: WebDAVResponse) -> Bool { (200..<300).contains(response.status) }
        let wrong = "\"note62-probe-no-such-version\""

        var created = try await put(first, "a", ["If-None-Match": "*"])
        var createOnlyAccepted = true
        if !succeeded(created) {
            // A service that does not know the header: write without it (then it is not honored for sure).
            createOnlyAccepted = false
            created = try await put(first, "a")
        }
        guard succeeded(created) else { throw S3Session.failure(created, "PUT", path: "probe") }
        profile.server = created.headers["server"] ?? ""
        let before = try await etag(first)
        guard succeeded(try await put(first, "b")) else { throw SyncAdapterError.server("probe: PUT failed") }
        let after = try await etag(first)
        profile.usableETags = before != nil && after != nil && before != after

        if createOnlyAccepted {
            profile.conditionalCreate = try await put(first, "c", ["If-None-Match": "*"]).status == 412
        }
        let matchWrong = try await put(first, "d", ["If-Match": wrong])
        if matchWrong.status == 412, let current = try await etag(first) {
            profile.conditionalMatch = succeeded(try await put(first, "e", ["If-Match": current]))
        }

        // The destination of a copy exists: a service that honors `If-None-Match` refuses it.
        _ = try await put(second, "x")
        let copy = try await session.send(
            "PUT", key: second,
            headers: [
                "x-amz-copy-source": "/" + S3Encoding.encode(session.configuration.bucket) + "/"
                    + S3Encoding.encode(first, keepSlash: true), "If-None-Match": "*",
            ])
        profile.conditionalCopy = copy.status == 412

        let refused = try await session.send("DELETE", key: first, headers: ["If-Match": wrong])
        let kept = try await etag(first)
        if refused.status == 412, let current = kept {
            let deleted = try await session.send("DELETE", key: first, headers: ["If-Match": current])
            let remaining = try await etag(first)
            profile.conditionalDelete = succeeded(deleted) && remaining == nil
        }
    }
}

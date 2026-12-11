import Foundation

/// ``SyncAdapter`` for S3 and S3 compatible services (`docs/06-sync.md`, ADR 0006).
///
/// - Requests: S3 REST over HTTP, signed with AWS Signature V4 (``SigV4``); no AWS SDK.
/// - Listing: `ListObjectsV2` with the vault prefix, page by page. S3 is flat, so there are no folders to create
///   or to skip; objects whose key ends with `/` (folder markers of consoles) are not listed.
/// - Versions: the ETag (an MD5 of the content, another form for multipart uploads; compared as an opaque string).
///   It follows the content, so a version is never "racy". The SHA-256 of the content is written as the metadata
///   `x-amz-meta-sha256` and returned by `stat`, `read` and `write`; a listing does not carry metadata, so the
///   capability ``SyncCapabilities/contentHash`` is not set.
/// - Writes: `PutObject` with `If-Match` / `If-None-Match: *` when the service honors them (the profile says so).
/// - Move: `CopyObject` then `DeleteObject` (S3 has no rename); never overwrites.
/// - Names are NFC. A key that is not in NFC is not listed (and so not touched), see ``listingIssues()``.
///
/// The adapter is an actor: requests of one adapter run one after another.
public actor S3Adapter: SyncAdapter {
    public nonisolated let identifier: String
    public nonisolated let capabilities: SyncCapabilities
    public nonisolated let profile: S3ServerProfile

    private let session: S3Session
    private let excludedFolderNames: Set<String>
    private let pageSize: Int?
    private var issues: [String] = []

    /// - Parameters:
    ///   - profile: the result of ``probe(configuration:credentials:transport:now:)``, saved with the account.
    ///   - excludedFolderNames: folders that are not listed (never synchronized anyway).
    ///   - pageSize: keys per page of a listing (`max-keys`); `nil` leaves it to the service (up to 1000).
    ///   - now: the clock of the signature; a skew of more than 15 minutes makes the service refuse requests.
    public init(
        configuration: S3Configuration, credentials: any S3CredentialProvider, profile: S3ServerProfile,
        transport: any WebDAVTransport = URLSessionTransport(), excludedFolderNames: Set<String> = [".git", ".trash"],
        pageSize: Int? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        session = S3Session(configuration: configuration, credentials: credentials, transport: transport, now: now)
        identifier = configuration.identifier
        self.profile = profile
        capabilities = profile.capabilities
        self.excludedFolderNames = excludedFolderNames
        self.pageSize = pageSize
    }

    /// Keys that were skipped in the last listing (not in NFC).
    public func listingIssues() -> [String] { issues }

    // MARK: SyncAdapter

    public func list(since token: String?) async throws -> RemoteListing {
        issues = []
        let prefix = session.configuration.prefix.isEmpty ? "" : session.configuration.prefix + "/"
        var files: [RemoteFileInfo] = []
        var continuation: String?
        repeat {
            var query = [(name: "list-type", value: "2"), (name: "encoding-type", value: "url")]
            if !prefix.isEmpty { query.append((name: "prefix", value: prefix)) }
            if let pageSize { query.append((name: "max-keys", value: String(pageSize))) }
            if let continuation { query.append((name: "continuation-token", value: continuation)) }
            let response = try await session.send("GET", query: query)
            guard response.status == 200 else { throw S3Session.failure(response, "ListObjectsV2", path: "") }
            let page = try S3ListPage.parse(response.body)
            for object in page.objects { addEntry(object, prefix: prefix, to: &files) }
            if page.isTruncated {
                guard let next = page.nextToken, !next.isEmpty, next != continuation else {
                    throw SyncAdapterError.server("ListObjectsV2: the listing does not continue")
                }
                continuation = next
            } else {
                continuation = nil
            }
        } while continuation != nil
        return RemoteListing(entries: files.sorted { $0.path < $1.path }, isComplete: true)
    }

    private func addEntry(_ object: S3ListPage.Object, prefix: String, to files: inout [RemoteFileInfo]) {
        guard object.key.hasPrefix(prefix) else { return }
        let path = String(object.key.dropFirst(prefix.count))
        if path.isEmpty || path.hasSuffix("/") || path.hasPrefix(".note62-probe-") { return }
        let folders = path.split(separator: "/").dropLast()
        if folders.contains(where: { excludedFolderNames.contains(String($0)) }) { return }
        // Compared by scalars: Swift's `==` would call NFC and NFD spellings equal.
        guard path.unicodeScalars.elementsEqual(path.precomposedStringWithCanonicalMapping.unicodeScalars) else {
            issues.append("name not in NFC on the server: \(path)")
            return
        }
        files.append(RemoteFileInfo(path: path, version: S3Session.quoted(object.etag), size: object.size))
    }

    public func stat(_ path: String) async throws -> RemoteFileInfo? {
        let response = try await session.send("HEAD", key: session.key(path))
        switch response.status {
        case 200: break
        case 404: return nil
        default: throw S3Session.failure(response, "HeadObject", path: path)
        }
        return RemoteFileInfo(
            path: path, version: S3Session.quoted(response.headers["etag"] ?? ""),
            size: Int64(response.headers["content-length"] ?? "") ?? 0,
            contentHash: S3Session.contentHash(response.headers))
    }

    public func read(_ path: String) async throws -> RemoteFile {
        let response = try await session.send("GET", key: session.key(path))
        guard response.status == 200 else { throw S3Session.failure(response, "GetObject", path: path) }
        // The hash is trusted only when it matches what arrived (an object written by another client has none).
        var hash = S3Session.contentHash(response.headers)
        if let value = hash, value != ContentHash.sha256Hex(response.body) { hash = nil }
        let info = RemoteFileInfo(
            path: path, version: S3Session.quoted(response.headers["etag"] ?? ""), size: Int64(response.body.count),
            contentHash: hash)
        return RemoteFile(info: info, data: response.body)
    }

    public func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        let hash = ContentHash.sha256Hex(data)
        var headers = ["Content-Type": "application/octet-stream", "x-amz-meta-sha256": hash]
        switch condition {
        case .createOnly:
            if profile.conditionalCreate { headers["If-None-Match"] = "*" }
        case .matches(let version):
            if profile.conditionalMatch { headers["If-Match"] = Self.strong(version) }
        }
        let response = try await session.send("PUT", key: session.key(path), headers: headers, body: data)
        guard (200..<300).contains(response.status) else {
            // S3 answers a missing object of an `If-Match` with 404 `NoSuchKey`: the remote side changed.
            if response.status == 404, case .matches = condition, S3XML.errorCode(response.body) == "NoSuchKey" {
                throw SyncAdapterError.preconditionFailed(path)
            }
            throw S3Session.failure(response, "PutObject", path: path)
        }
        if let etag = response.headers["etag"], !etag.isEmpty {
            return RemoteFileInfo(
                path: path, version: S3Session.quoted(etag), size: Int64(data.count), contentHash: hash)
        }
        guard let current = try await stat(path) else {
            throw SyncAdapterError.server("PutObject: object missing afterwards")
        }
        return current
    }

    public func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        if !profile.conditionalCopy, try await stat(destination) != nil {
            throw SyncAdapterError.alreadyExists(destination)
        }
        var headers = [
            "x-amz-copy-source": "/" + S3Encoding.encode(session.configuration.bucket) + "/"
                + S3Encoding.encode(session.key(source), keepSlash: true)
        ]
        if profile.conditionalCopy { headers["If-None-Match"] = "*" }
        let response = try await session.send("PUT", key: session.key(destination), headers: headers)
        guard (200..<300).contains(response.status) else {
            if response.status == 412 { throw SyncAdapterError.alreadyExists(destination) }
            throw S3Session.failure(response, "CopyObject", path: source)
        }
        // S3 may answer 200 and put an error into the body.
        if let code = S3XML.errorCode(response.body) {
            if code == "NoSuchKey" { throw SyncAdapterError.notFound(source) }
            if code == "PreconditionFailed" { throw SyncAdapterError.alreadyExists(destination) }
            throw SyncAdapterError.server("CopyObject: \(code)")
        }
        try await delete(source, ifVersion: nil)
        guard let current = try await stat(destination) else { throw SyncAdapterError.notFound(destination) }
        return current
    }

    public func delete(_ path: String, ifVersion version: String?) async throws {
        var headers: [String: String] = [:]
        if let version {
            if profile.conditionalDelete {
                headers["If-Match"] = Self.strong(version)
            } else {
                // No conditional delete: look first (a short window remains).
                guard let current = try await stat(path) else { return }
                if !RemoteVersion.same(current.version, S3Session.quoted(version)) {
                    throw SyncAdapterError.preconditionFailed(path)
                }
            }
        }
        let response = try await session.send("DELETE", key: session.key(path), headers: headers)
        switch response.status {
        case 200, 202, 204, 404: return
        default: throw S3Session.failure(response, "DeleteObject", path: path)
        }
    }

    /// `If-Match` uses strong comparison, so a weak validator is sent in its strong form.
    private static func strong(_ version: String) -> String {
        S3Session.quoted(version.hasPrefix("W/") ? String(version.dropFirst(2)) : version)
    }
}

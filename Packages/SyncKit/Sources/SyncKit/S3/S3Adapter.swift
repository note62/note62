import Foundation

/// ``SyncAdapter`` for S3 and S3 compatible services (`docs/06-sync.md`, ADR 0006).
///
/// - Requests: S3 REST over HTTP, signed with AWS Signature V4 (``SigV4``); no AWS SDK.
/// - Listing: `ListObjectsV2` with the vault prefix, page by page.
/// - Folders (#982): S3 is flat, so a folder is the usual zero-byte marker object `folder/`, as consoles make it.
///   Only the markers are folders of a listing (``RemoteListing/folders``), not the folders a key merely passes
///   through: such a folder would vanish with its last file, and the engine would take that for a deletion of the
///   folder. The engine makes a marker for every folder it synchronizes. A key ending with `/` that is not empty
///   is neither a file nor a folder and is left alone.
/// - Versions: the ETag (an MD5 of the content, another form for multipart uploads; compared as an opaque string).
///   It follows the content, so a version is never "racy". The SHA-256 of the content is written as the metadata
///   `x-amz-meta-sha256` and returned by `stat`, `read` and `write`; a listing does not carry metadata, so the
///   capability ``SyncCapabilities/contentHash`` is not set.
/// - Writes: `PutObject` with `If-Match` / `If-None-Match: *` when the service honors them (the profile says so).
/// - Move: `CopyObject` then `DeleteObject` (S3 has no rename); never overwrites.
/// - Names are NFC. A key that is not in NFC is not listed (and so not touched), see ``listingIssues()``.
///
/// The adapter is an actor, but an actor is reentrant at every request: the engine uses one adapter for one run at a
/// time, concurrent `list` calls would share `listingIssues()`.
public actor S3Adapter: SyncAdapter {
    public nonisolated let identifier: String
    public nonisolated let capabilities: SyncCapabilities
    public nonisolated let profile: S3ServerProfile

    let session: S3Session
    private let excludedFolderNames: Set<String>
    private let pageSize: Int?
    private var issues: [ListingIssue] = []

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
    public func listingIssues() -> [String] { issues.map(\.description) }

    /// The same as ``listingIssues()``, with the kind of each.
    public func listingProblems() async -> [ListingIssue] { issues }

    // MARK: SyncAdapter

    public func list(since token: String?) async throws -> RemoteListing {
        issues = []
        let prefix = session.configuration.prefix.isEmpty ? "" : session.configuration.prefix + "/"
        var files: [RemoteFileInfo] = []
        var folders: [String] = []
        var continuation: String?
        repeat {
            var query = [(name: "list-type", value: "2"), (name: "encoding-type", value: "url")]
            if !prefix.isEmpty { query.append((name: "prefix", value: prefix)) }
            if let pageSize { query.append((name: "max-keys", value: String(pageSize))) }
            if let continuation { query.append((name: "continuation-token", value: continuation)) }
            let response = try await session.send("GET", query: query)
            guard response.status == 200 else { throw S3Session.failure(response, "ListObjectsV2", path: "") }
            let page = try S3ListPage.parse(response.body)
            for object in page.objects { addEntry(object, prefix: prefix, to: &files, folders: &folders) }
            if page.isTruncated {
                guard let next = page.nextToken, !next.isEmpty, next != continuation else {
                    throw SyncAdapterError.server("ListObjectsV2: the listing does not continue")
                }
                continuation = next
            } else {
                continuation = nil
            }
        } while continuation != nil
        issues = ListingIssue.markingCollisions(issues, keptPaths: Set(files.map(\.path)))
        return RemoteListing(entries: files.sorted { $0.path < $1.path }, isComplete: true, folders: folders.sorted())
    }

    private func addEntry(
        _ object: S3ListPage.Object, prefix: String, to files: inout [RemoteFileInfo], folders: inout [String]
    ) {
        guard object.key.hasPrefix(prefix) else { return }
        var path = String(object.key.dropFirst(prefix.count))
        // A marker of a folder (`folder/`); one with content is no marker and is not touched.
        let isMarker = path.hasSuffix("/")
        if isMarker {
            guard object.size == 0 else { return }
            path.removeLast()
        }
        if path.isEmpty || path.hasPrefix(".note62-probe-") { return }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        if isMarker && components.contains(where: \.isEmpty) { return }
        let above = isMarker ? components[...] : components.dropLast()
        if above.contains(where: { excludedFolderNames.contains(String($0)) }) { return }
        // Compared by scalars: Swift's `==` would call NFC and NFD spellings equal.
        guard path.unicodeScalars.elementsEqual(path.precomposedStringWithCanonicalMapping.unicodeScalars) else {
            // A marker keeps its slash: it is the name of that object, and no file repair takes it for a file.
            let issue = ListingIssue(kind: .nameNotNFC, name: isMarker ? path + "/" : path)
            if !issues.contains(issue) { issues.append(issue) }
            return
        }
        if isMarker {
            folders.append(path)
        } else {
            files.append(RemoteFileInfo(path: path, version: S3Session.quoted(object.etag), size: object.size))
        }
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
            contentHash: hash, modified: WebDAVSession.lastModified(response.headers))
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
        // Separate request: another client may have replaced the object meanwhile (see the WebDAV adapter).
        if current.size != Int64(data.count) || (current.contentHash.map { $0 != hash } ?? false) {
            throw SyncAdapterError.preconditionFailed(path)
        }
        // Only the hash written with the object proves that the version belongs to these bytes; an object without
        // it (replaced by a client that does not write it) may be someone else's: untrusted until read.
        var verified = current
        if current.contentHash != hash { verified.isRacy = true }
        return verified
    }

    public func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        if !profile.conditionalCopy, try await stat(destination) != nil {
            throw SyncAdapterError.alreadyExists(destination)
        }
        // The copy and the deletion are conditioned on the version of the source seen here, so a newer source
        // (another device edited it meanwhile) is never deleted: it stays for the next decision.
        guard let sourceInfo = try await stat(source) else { throw SyncAdapterError.notFound(source) }
        var headers = [
            "x-amz-copy-source": "/" + S3Encoding.encode(session.configuration.bucket) + "/"
                + S3Encoding.encode(session.key(source), keepSlash: true),
            "x-amz-copy-source-if-match": Self.strong(sourceInfo.version),
        ]
        if profile.conditionalCopy { headers["If-None-Match"] = "*" }
        let response = try await session.send("PUT", key: session.key(destination), headers: headers)
        guard (200..<300).contains(response.status) else {
            if response.status == 412 { throw try await copyConditionFailed(source: source, destination: destination) }
            throw S3Session.failure(response, "CopyObject", path: source)
        }
        // S3 may answer 200 and put an error into the body.
        if let code = S3XML.errorCode(response.body) {
            if code == "NoSuchKey" { throw SyncAdapterError.notFound(source) }
            if code == "PreconditionFailed" {
                throw try await copyConditionFailed(source: source, destination: destination)
            }
            throw SyncAdapterError.server("CopyObject: \(code)")
        }
        try await delete(source, ifVersion: sourceInfo.version)
        guard let current = try await stat(destination) else { throw SyncAdapterError.notFound(destination) }
        return current
    }

    /// 412 of a copy: the destination exists, or the source is no longer the version that was seen.
    private func copyConditionFailed(source: String, destination: String) async throws -> SyncAdapterError {
        if try await stat(destination) != nil { return .alreadyExists(destination) }
        return .preconditionFailed(source)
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

    public func removeUnaddressableName(_ issue: ListingIssue) async throws {
        guard issue.kind == .nameNotNFC else { throw SyncAdapterError.rejected("not a name in another Unicode form") }
        // Only a file is replaced: a folder marker is refused (as a WebDAV collection is), nothing is deleted.
        guard !issue.name.hasSuffix("/") else { throw SyncAdapterError.rejected("a folder marker: \(issue.name)") }
        let response = try await session.send("DELETE", key: session.rawKey(issue.name), normalizingKey: false)
        switch response.status {
        case 200, 202, 204, 404: return
        default: throw S3Session.failure(response, "DeleteObject", path: issue.name)
        }
    }

    /// `If-Match` uses strong comparison, so a weak validator is sent in its strong form.
    static func strong(_ version: String) -> String {
        S3Session.quoted(version.hasPrefix("W/") ? String(version.dropFirst(2)) : version)
    }
}

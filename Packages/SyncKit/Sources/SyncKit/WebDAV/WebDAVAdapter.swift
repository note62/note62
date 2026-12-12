import Foundation

/// ``SyncAdapter`` for WebDAV servers (`docs/06-sync.md`, ADR 0003).
///
/// - Listing: `PROPFIND` with `Depth: 1`, folder by folder (many servers refuse `infinity`).
/// - Versions: the ETag; on a server without usable ETags (``WebDAVServerProfile/usableETags``) `lm:<last
///   modified>|<size>`, which cannot see a rewrite with the same size in the same second (ADR 0003 point 3).
/// - Writes: `PUT` with `If-Match` / `If-None-Match: *` when the server honors them (the profile says so); missing
///   folders are created with `MKCOL`. `MOVE` never overwrites.
/// - Names are NFC. Two remote names that are the same after normalization are not listed (the first wins) and
///   reported by ``listingIssues()``, so neither is overwritten.
///
/// The adapter is an actor, but an actor is reentrant at every request: the engine uses one adapter for one run at a
/// time, concurrent `list` calls would share `listingIssues()`.
public actor WebDAVAdapter: SyncAdapter {
    public nonisolated let identifier: String
    public nonisolated let capabilities: SyncCapabilities
    public nonisolated let profile: WebDAVServerProfile

    private let session: WebDAVSession
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let excludedFolderNames: Set<String>
    private var issues: [String] = []

    /// - Parameters:
    ///   - baseURL: the vault folder on the server (for example `https://host/remote.php/dav/files/me/Vault/`).
    ///   - profile: the result of ``probe(baseURL:credentials:transport:sleep:)``, saved with the account.
    ///   - excludedFolderNames: folders that are not listed (never synchronized anyway).
    ///   - extraHeaders: HTTP headers sent with every request, for an access gateway in front of the server. The
    ///     values are secrets: keep them in the Keychain, not in the vault.
    public init(
        baseURL: URL, credentials: any WebDAVCredentialProvider, profile: WebDAVServerProfile,
        transport: any WebDAVTransport = URLSessionTransport(), excludedFolderNames: Set<String> = [".git", ".trash"],
        extraHeaders: [String: String] = [:],
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        session = WebDAVSession(
            baseURL: baseURL, credentials: credentials, transport: transport, extraHeaders: extraHeaders)
        var components = URLComponents(url: session.baseURL, resolvingAgainstBaseURL: false)
        components?.user = nil
        components?.password = nil
        identifier = components?.string ?? session.baseURL.absoluteString
        self.profile = profile
        capabilities = profile.capabilities
        self.sleep = sleep
        self.excludedFolderNames = excludedFolderNames
    }

    /// Names that collided after normalization in the last listing (see the type's documentation).
    public func listingIssues() -> [String] { issues }

    // MARK: SyncAdapter

    public func list(since token: String?) async throws -> RemoteListing {
        issues = []
        var files: [RemoteFileInfo] = []
        var seen: Set<String> = []
        var queue = [""]
        while !queue.isEmpty {
            let folder = queue.removeFirst()
            guard let resources = try await session.propfind(folder, depth: "1", collection: true) else {
                if folder.isEmpty { throw SyncAdapterError.notFound("root folder") }
                continue  // removed while listing
            }
            // A listing in which not one address lies below the base URL is not an empty vault: the server (or a proxy
            // in front of it) spells its addresses another way than the base URL does. Say so instead of syncing
            // against an "empty" remote.
            if !resources.isEmpty && !resources.contains(where: { session.relativePath(ofHref: $0.href) != nil }) {
                throw SyncAdapterError.server("PROPFIND: no address in the listing lies below the base URL")
            }
            for resource in resources {
                guard let names = session.relativePath(ofHref: resource.href), !names.normalized.isEmpty,
                    names.normalized != folder
                else { continue }
                let path = names.normalized
                let name = path.split(separator: "/").last.map(String.init) ?? path
                if resource.isCollection {
                    if !excludedFolderNames.contains(name) { queue.append(path) }
                    continue
                }
                // A name the server stores in another normalization (NFD) cannot be addressed by its NFC form
                // (Apache and nginx treat them as different files, ADR 0003 point 7): not listed, so not touched.
                // Compared by scalars: Swift's `==` would call NFC and NFD spellings equal.
                guard names.raw.unicodeScalars.elementsEqual(path.unicodeScalars) else {
                    issues.append("name not in NFC on the server: \(names.raw)")
                    continue
                }
                guard seen.insert(path).inserted else {
                    issues.append("duplicate name: \(path)")
                    continue
                }
                files.append(info(for: resource, path: path))
            }
        }
        return RemoteListing(entries: files.sorted { $0.path < $1.path }, isComplete: true)
    }

    public func stat(_ path: String) async throws -> RemoteFileInfo? {
        guard let resource = try await session.propfind(path, depth: "0", collection: false)?.first,
            !resource.isCollection
        else { return nil }
        return info(for: resource, path: path)
    }

    public func read(_ path: String) async throws -> RemoteFile {
        let response = try await session.send("GET", path)
        guard response.status == 200 else { throw WebDAVSession.failure(response, "GET", path: path) }
        var version = response.headers["etag"]
        var statRacy: Bool?
        if !profile.usableETags, let lastModified = response.headers["last-modified"] {
            // Derived from this very response (same form as in a listing), so the version always belongs to
            // the bytes returned, even when another client rewrites the file right after the download.
            version = "lm:\(lastModified)|\(response.body.count)"
            statRacy = Self.isFresh(
                lastModified: lastModified, observed: response.headers["date"].flatMap(WebDAVSession.parseHTTPDate))
        } else if !profile.usableETags || version == nil {
            guard let current = try await stat(path) else { throw SyncAdapterError.notFound(path) }
            // The metadata must describe the downloaded bytes: a different size means a rewrite in between.
            guard current.size == Int64(response.body.count) else {
                throw SyncAdapterError.server("GET: file changed while downloading")
            }
            version = current.version
            // A separate request: the file may have been replaced since the download, even by the same size.
            // The version stays untrusted (racy), so the next run reads the content before relying on it.
            statRacy = true
        }
        var racy = false
        if let version {
            racy = isRacy(
                version: version, lastModified: response.headers["last-modified"],
                observed: response.headers["date"].flatMap(WebDAVSession.parseHTTPDate))
        }
        let info = RemoteFileInfo(
            path: path, version: version ?? "", size: Int64(response.body.count), isRacy: statRacy ?? racy)
        return RemoteFile(info: info, data: response.body)
    }

    public func write(_ path: String, data: Data, condition: WriteCondition) async throws -> RemoteFileInfo {
        var response = try await put(path, data: data, condition: condition)
        if response.status == 409 {  // a parent folder is missing
            try await session.ensureFolder(VaultPathHelper.parent(of: path))
            response = try await put(path, data: data, condition: condition)
        }
        if response.status == 412, case .matches(let version) = condition, version.hasPrefix("W/") {
            // Apache calls a file changed less than a second ago weak and then refuses it in `If-Match`.
            // After the second passes the same ETag is strong: look again and retry once (ADR 0003 point 4).
            await sleep(1.5)
            if let current = try await stat(path), RemoteVersion.same(current.version, version) {
                response = try await put(path, data: data, condition: .matches(version: current.version))
            }
        }
        guard (200..<300).contains(response.status) else {
            throw WebDAVSession.failure(response, "PUT", path: path)
        }
        if profile.usableETags, let etag = response.headers["etag"], !etag.hasPrefix("W/") {
            return RemoteFileInfo(
                path: path, version: etag, size: Int64(data.count), isRacy: profile.unreliableETags)
        }
        guard var current = try await stat(path) else { throw SyncAdapterError.server("PUT: file missing afterwards") }
        // The `stat` is a separate request: another client may have replaced the file since the PUT. A different
        // size proves it; the same size cannot be told apart, so the version is marked racy and the next run
        // reads the content before it trusts it.
        guard current.size == Int64(data.count) else { throw SyncAdapterError.preconditionFailed(path) }
        current.isRacy = true
        return current
    }

    public func move(from source: String, to destination: String) async throws -> RemoteFileInfo {
        func attempt() async throws -> WebDAVResponse {
            try await session.send(
                "MOVE", source,
                headers: ["Destination": session.url(destination).absoluteString, "Overwrite": "F"])
        }
        var response = try await attempt()
        // A missing folder of the destination is 409 by the RFC, but Apache 2.4 answers 500 ("Could not rename
        // resource") and other servers may use 404: create the folder and try once more (if the source is the
        // missing one, the second answer says so).
        if ![200, 201, 204, 412].contains(response.status), response.status != 401 {
            try await session.ensureFolder(VaultPathHelper.parent(of: destination))
            response = try await attempt()
        }
        switch response.status {
        case 200, 201, 204: break
        case 412: throw SyncAdapterError.alreadyExists(destination)
        default: throw WebDAVSession.failure(response, "MOVE", path: source)
        }
        guard let current = try await stat(destination) else { throw SyncAdapterError.notFound(destination) }
        return current
    }

    public func delete(_ path: String, ifVersion version: String?) async throws {
        func attempt(_ version: String?) async throws -> WebDAVResponse {
            var headers: [String: String] = [:]
            if let version, profile.conditionalMatch, profile.usableETags { headers["If-Match"] = Self.strong(version) }
            return try await session.send("DELETE", path, headers: headers)
        }
        var response = try await attempt(version)
        if response.status == 412, let version, version.hasPrefix("W/") {
            // Weak while fresh, same as in `write`: wait out the second and retry with the current version.
            await sleep(1.5)
            if let current = try await stat(path), RemoteVersion.same(current.version, version) {
                response = try await attempt(current.version)
            }
        }
        switch response.status {
        case 200, 202, 204, 404: return
        default: throw WebDAVSession.failure(response, "DELETE", path: path)
        }
    }

    // MARK: Helpers

    private func put(_ path: String, data: Data, condition: WriteCondition) async throws -> WebDAVResponse {
        var headers: [String: String] = [:]
        switch condition {
        case .createOnly:
            if profile.conditionalCreate { headers["If-None-Match"] = "*" }
        case .matches(let version):
            if profile.conditionalMatch && profile.usableETags { headers["If-Match"] = Self.strong(version) }
        }
        return try await session.send("PUT", path, headers: headers, body: data)
    }

    /// Could another write of the same size still get this version (see ``RemoteFileInfo/isRacy``)? A weak ETag
    /// says so itself. A server whose ETags are made of coarse time (``WebDAVServerProfile/unreliableETags``) can
    /// repeat one within the time tick of the last write, so a file written less than two seconds before the
    /// answer (by the server's own clock, the `Date` header) is racy; without a modification time it is not.
    private func isRacy(version: String, lastModified: String?, observed: Date?) -> Bool {
        if version.hasPrefix("W/") { return true }
        guard profile.unreliableETags, let lastModified, let modified = WebDAVSession.parseHTTPDate(lastModified)
        else { return false }
        return (observed ?? Date()).timeIntervalSince(modified) < 2
    }

    /// Written less than two seconds before the server's answer (`observed`); unknown times count as settled.
    private static func isFresh(lastModified: String?, observed: Date?) -> Bool {
        guard let lastModified, let modified = WebDAVSession.parseHTTPDate(lastModified) else { return false }
        return (observed ?? Date()).timeIntervalSince(modified) < 2
    }

    /// `If-Match` uses strong comparison, so a weak validator is sent in its strong form.
    private static func strong(_ version: String) -> String {
        version.hasPrefix("W/") ? String(version.dropFirst(2)) : version
    }

    private func info(for resource: DAVResource, path: String) -> RemoteFileInfo {
        let size = resource.contentLength ?? 0
        if profile.usableETags, let etag = resource.etag {
            let racy = isRacy(version: etag, lastModified: resource.lastModified, observed: resource.observed)
            return RemoteFileInfo(path: path, version: etag, size: size, isRacy: racy)
        }
        // Time and size cannot see a rewrite of the same size within the same second: such a version is racy until
        // the second is over (by the server's own clock, the `Date` header).
        return RemoteFileInfo(
            path: path, version: "lm:\(resource.lastModified ?? "")|\(size)", size: size,
            isRacy: Self.isFresh(lastModified: resource.lastModified, observed: resource.observed))
    }
}

/// Path helpers on plain strings (the adapter does not depend on the vault being open).
enum VaultPathHelper {
    static func parent(of path: String) -> String {
        guard let index = path.lastIndex(of: "/") else { return "" }
        return String(path[..<index])
    }
}

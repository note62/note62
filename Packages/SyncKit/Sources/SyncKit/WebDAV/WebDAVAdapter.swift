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
    private var issues: [ListingIssue] = []
    private struct FolderSnapshot {
        var etag: String
        var files: [RemoteFileInfo]
        /// Every folder below it.
        var folders: [String] = []
    }
    /// What the last listing found in every folder, by the folder's ETag (``reusableSnapshot(of:etag:)``).
    private var folderSnapshots: [String: FolderSnapshot] = [:]
    private var listingsSinceFullWalk = 0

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
            baseURL: baseURL, credentials: credentials, transport: transport, extraHeaders: extraHeaders, sleep: sleep)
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
    public func listingIssues() -> [String] { issues.map(\.description) }

    /// The same as ``listingIssues()``, with the kind of each.
    public func listingProblems() async -> [ListingIssue] { issues }

    // MARK: SyncAdapter

    public func list(since token: String?) async throws -> RemoteListing {
        issues = []
        guard capabilities.contains(.changeToken) else {
            let listing = try await fullListing()
            markCollisions(among: listing.files)
            return RemoteListing(entries: listing.files, isComplete: true, folders: listing.walk.folders.sorted())
        }
        if let token, let incremental = try await listChanges(since: token) { return incremental }
        // No cursor, one the server refuses (another run of the server, a log that was cut) or changes the server
        // cannot list: everything is listed. The cursor is taken before, so a change made during the listing is
        // reported again by the next one (it is never missed).
        let cursor = try await fetchChanges(since: nil)?.cursor
        let listing = try await fullListing()
        markCollisions(among: listing.files)
        return RemoteListing(
            entries: listing.files, token: cursor, isComplete: true, folders: listing.walk.folders.sorted())
    }

    /// Says for every name that is not in NFC which listed file it collides with (see ``ListingIssue/collidesWith``).
    private func markCollisions(among files: [RemoteFileInfo]) {
        issues = ListingIssue.markingCollisions(issues, keptPaths: Set(files.map(\.path)))
    }

    /// The cursor of the server now (`note62d` with the `changes` feature), `nil` for any other server or when it
    /// does not answer with one. The WebSocket client uses it to ask whether anything changed while it was cut off.
    public func currentCursor() async throws -> String? {
        guard capabilities.contains(.changeToken) else { return nil }
        return try await fetchChanges(since: nil)?.cursor
    }

    /// Where the WebSocket of the notifications is and how to log in to it (`note62d` with the `notify` feature),
    /// `nil` for any other server. The headers hold the credential and the gateway headers of the account: they are
    /// secrets, never to be logged.
    public func notificationEndpoint() async throws -> NotificationEndpoint? {
        guard profile.note62d?.supports("notify") == true else { return nil }
        var components = URLComponents(
            url: session.url(DAVExtension.folder + "/" + DAVExtension.notify), resolvingAgainstBaseURL: false)
        switch components?.scheme?.lowercased() {
        case "https": components?.scheme = "wss"
        case "http": components?.scheme = "ws"
        default: return nil
        }
        guard let url = components?.url else { return nil }
        return NotificationEndpoint(url: url, headers: try await session.allHeaders())
    }

    // MARK: Listing

    private struct Walk {
        var files: [RemoteFileInfo] = []
        var seen: Set<String> = []
        /// The ETag of every folder met (or skipped) on the way, by path.
        var folderETags: [String: String] = [:]
        /// Folders whose files were taken from the earlier listing.
        var reused: [String] = []
        /// Every folder below the start, the skipped ones and those inside them too.
        var folders: Set<String> = []
    }

    /// The files of a folder and all below it, folder by folder (`start` is "" for the whole vault). `nil` when
    /// the folder is gone. With `skipUnchanged`, a subfolder whose ETag is the one of the earlier listing is not
    /// listed again (``reusableSnapshot(of:etag:)``).
    private func walk(from start: String, skipUnchanged: Bool) async throws -> Walk? {
        var result = Walk()
        var queue = [start]
        while !queue.isEmpty {
            let folder = queue.removeFirst()
            guard let resources = try await session.propfind(folder, depth: "1", collection: true) else {
                if folder == start { return nil }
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
                    guard !excludedFolderNames.contains(name), !name.hasPrefix(WebDAVAdapter.probeFolderPrefix)
                    else { continue }
                    if let etag = resource.etag { result.folderETags[path] = etag }
                    // A collection named in another normalization (NFD) cannot be addressed by its NFC form either:
                    // not reported as a folder, so it is neither created here nor taken for one that can be deleted.
                    if names.raw.unicodeScalars.elementsEqual(path.unicodeScalars) {
                        result.folders.insert(path)
                    } else {
                        issues.append(ListingIssue(kind: .nameNotNFC, name: names.raw))
                    }
                    if skipUnchanged, let etag = resource.etag, let snapshot = reusableSnapshot(of: path, etag: etag) {
                        for file in snapshot.files where result.seen.insert(file.path).inserted {
                            result.files.append(file)
                        }
                        result.folders.formUnion(snapshot.folders)
                        result.reused.append(path)
                    } else {
                        queue.append(path)
                    }
                    continue
                }
                // A name the server stores in another normalization (NFD) cannot be addressed by its NFC form
                // (Apache and nginx treat them as different files, ADR 0003 point 7): not listed, so not touched.
                // Compared by scalars: Swift's `==` would call NFC and NFD spellings equal.
                guard names.raw.unicodeScalars.elementsEqual(path.unicodeScalars) else {
                    issues.append(ListingIssue(kind: .nameNotNFC, name: names.raw))
                    continue
                }
                guard result.seen.insert(path).inserted else {
                    issues.append(ListingIssue(kind: .duplicateName, name: path))
                    continue
                }
                result.files.append(info(for: resource, path: path))
            }
        }
        return result
    }

    /// The whole vault. Skips the subfolders that did not change when the server proved that its folder ETags
    /// follow every change below them (``WebDAVServerProfile/folderETagsDeep``); every ``fullListingEvery``th listing
    /// looks at everything anyway.
    private func fullListing() async throws -> (files: [RemoteFileInfo], walk: Walk) {
        let skip = profile.folderETagsDeep && listingsSinceFullWalk < Self.fullListingEvery
        guard let walk = try await walk(from: "", skipUnchanged: skip) else {
            throw SyncAdapterError.notFound("root folder")
        }
        listingsSinceFullWalk = skip ? listingsSinceFullWalk + 1 : 0
        rememberFolders(of: walk)
        return (walk.files.sorted { $0.path < $1.path }, walk)
    }

    /// Files of the folder as of the earlier listing, when its ETag is still the same. Not when any of them was
    /// written so recently that its own version could not be trusted yet (``RemoteFileInfo/isRacy``): a server
    /// with ETags made of coarse time may give the folder the same ETag for a second change.
    private func reusableSnapshot(of path: String, etag: String) -> FolderSnapshot? {
        guard let snapshot = folderSnapshots[path], snapshot.etag == etag, !snapshot.files.contains(where: \.isRacy)
        else { return nil }
        return snapshot
    }

    private func rememberFolders(of walk: Walk) {
        // A listing with problems (names that collide) is never reused: what is not listed has to be seen again.
        guard issues.isEmpty, profile.folderETagsDeep else {
            folderSnapshots = [:]
            return
        }
        var etags = walk.folderETags
        // What lies inside a skipped folder is not in `folderETags`: it is as it was.
        for top in walk.reused {
            for (path, snapshot) in folderSnapshots where path.hasPrefix(top + "/") { etags[path] = snapshot.etag }
        }
        var files: [String: [RemoteFileInfo]] = [:]
        for file in walk.files {
            var folder = VaultPathHelper.parent(of: file.path)
            while !folder.isEmpty {
                files[folder, default: []].append(file)
                folder = VaultPathHelper.parent(of: folder)
            }
        }
        var folders: [String: [String]] = [:]
        for path in walk.folders {
            var folder = VaultPathHelper.parent(of: path)
            while !folder.isEmpty {
                folders[folder, default: []].append(path)
                folder = VaultPathHelper.parent(of: folder)
            }
        }
        var snapshots: [String: FolderSnapshot] = [:]
        for (path, etag) in etags {
            snapshots[path] = FolderSnapshot(etag: etag, files: files[path] ?? [], folders: folders[path] ?? [])
        }
        folderSnapshots = snapshots
    }

    // MARK: Changes since a cursor (`note62d`)

    private struct ChangesAnswer {
        var cursor: String
        var paths: [String]
        var reset: Bool
    }

    /// `GET <vault>/.note62d/changes?since=<cursor>`. `nil` when the server does not give a usable answer (it does not
    /// know the address, refuses the cursor, sends something else): the caller lists everything. A network or
    /// server failure and a refused login are thrown, as for any other request.
    private func fetchChanges(since cursor: String?) async throws -> ChangesAnswer? {
        let query = cursor.map { "since=" + WebDAVSession.encodeQueryValue($0) }
        let response = try await session.send("GET", DAVExtension.folder + "/" + DAVExtension.changes, query: query)
        switch response.status {
        case 200: break
        case 500...: throw SyncAdapterError.server("changes: HTTP \(response.status)")
        default: return nil
        }
        guard let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any],
            let cursor = object["cursor"] as? String, !cursor.isEmpty
        else { return nil }
        let paths = (object["paths"] as? [String]) ?? []
        return ChangesAnswer(cursor: cursor, paths: paths, reset: (object["reset"] as? Bool) ?? false)
    }

    /// More changed paths than this are cheaper to find out by listing the whole vault.
    static let maximumChangedPaths = 100
    /// Every this many listings that skip unchanged folders, one looks at all of them.
    static let fullListingEvery = 10

    /// The files that changed since `token`, looked at one by one. `nil` means "list everything instead": the server
    /// asks for it (`reset`), does not know the cursor, or the answer cannot be trusted.
    private func listChanges(since token: String) async throws -> RemoteListing? {
        guard let answer = try await fetchChanges(since: token), !answer.reset,
            answer.paths.count <= Self.maximumChangedPaths
        else { return nil }
        var entries: [String: RemoteFileInfo] = [:]
        var deleted: [String] = []
        var folders: [String] = []
        var existingFolders: Set<String> = []
        var seenPaths: Set<String> = []
        for raw in answer.paths {
            // A path that is not a plain relative path says the answer is not what we expect.
            guard let path = Self.normalizedChangePath(raw) else { return nil }
            guard seenPaths.insert(path).inserted else { continue }
            let names = path.split(separator: "/").map(String.init)
            if names.contains(where: { excludedFolderNames.contains($0) }) { continue }
            // The temporary folder of a capability probe (of this or another device) is nothing to synchronize.
            if names.contains(where: { $0.hasPrefix(WebDAVAdapter.probeFolderPrefix) }) { continue }
            // Listing skips a name in another normalization (NFD), because it cannot be addressed by its NFC form;
            // here the same, and it must not be taken for a deletion.
            guard raw.unicodeScalars.elementsEqual(path.unicodeScalars) else {
                issues.append(ListingIssue(kind: .nameNotNFC, name: raw))
                continue
            }
            switch try await classify(path) {
            case .none: return nil
            case .some(.folder): folders.append(path)
            case .some(.file(let info)): entries[path] = info
            case .some(.gone): deleted.append(path)
            }
        }
        var complete: [String] = []
        for folder in folders {
            // Everything below a folder that changed (it was moved, or the server lost track of what happened).
            guard let walk = try await walk(from: folder, skipUnchanged: false) else {
                deleted.append(folder)
                continue
            }
            for file in walk.files { entries[file.path] = file }
            existingFolders.insert(folder)
            existingFolders.formUnion(walk.folders)
            complete.append(folder)
        }
        return RemoteListing(
            entries: entries.values.sorted { $0.path < $1.path }, deleted: deleted, token: answer.cursor,
            isComplete: false, completeFolders: complete, folders: existingFolders.sorted())
    }

    private enum PathState {
        case file(RemoteFileInfo)
        case folder
        case gone
    }

    /// What the server has at `path` now. `nil` when its answer cannot be trusted (it is about another address).
    private func classify(_ path: String) async throws -> PathState? {
        switch try await describe(path, collection: false) {
        case .mismatch: return nil
        case .found(let resource): return resource.isCollection ? .folder : .file(info(for: resource, path: path))
        case .absent: break
        }
        // Gone as a file. Apache answers a folder asked for without "/" with a redirect, which is "not found"
        // above: ask for it as a folder before it is taken for deleted.
        switch try await describe(path, collection: true) {
        case .mismatch: return nil
        case .found(let resource) where resource.isCollection: return .folder
        // Not there as a file a moment ago, there as one now: the server changed while it was asked.
        case .found: return nil
        case .absent: return .gone
        }
    }

    private enum Description {
        case absent
        case found(DAVResource)
        /// The answer is about another address than the one asked for (a server that ignores case, a redirect it
        /// does not say): what it says cannot be taken for the state of this path.
        case mismatch
    }

    /// `PROPFIND Depth: 0` of one path, checked to be an answer about that very path.
    private func describe(_ path: String, collection: Bool) async throws -> Description {
        guard let resources = try await session.propfind(path, depth: "0", collection: collection),
            !resources.isEmpty
        else { return .absent }
        let own = resources.first {
            guard let names = session.relativePath(ofHref: $0.href) else { return false }
            return names.normalized.unicodeScalars.elementsEqual(path.unicodeScalars)
        }
        return own.map { .found($0) } ?? .mismatch
    }

    private static func normalizedChangePath(_ raw: String) -> String? {
        let path = raw.precomposedStringWithCanonicalMapping
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasSuffix("/"),
            !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), !path.contains("\0")
        else { return nil }
        return path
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

// Deletions of folders (#982) and of unaddressable names, apart from the actor body to keep it readable.
extension WebDAVAdapter {
    public func removeUnaddressableName(_ issue: ListingIssue) async throws {
        guard issue.kind == .nameNotNFC else { throw SyncAdapterError.rejected("not a name in another Unicode form") }
        // Only a file: a collection of that name (a folder in NFD) would go with everything in it, which no local
        // file replaces. A redirect is a folder asked for without "/" (Apache); a name that is gone needs nothing.
        var resources = try await session.propfind(issue.name, depth: "0", collection: false, normalizing: false)
        if resources == nil {
            resources = try await session.propfind(issue.name, depth: "0", collection: true, normalizing: false)
        }
        guard let resources else { return }
        guard !resources.contains(where: \.isCollection) else {
            throw SyncAdapterError.rejected("not a file: \(issue.name)")
        }
        let response = try await session.send("DELETE", issue.name, normalizing: false)
        switch response.status {
        case 200, 202, 204, 404: return
        default: throw WebDAVSession.failure(response, "DELETE", path: issue.name)
        }
    }

    public func createFolder(_ path: String) async throws { try await session.ensureFolder(path) }

    /// Looks into the folder first and deletes it only when it is empty. Where the folder's ETag follows every change
    /// below it (`note62d`, a server the probe proved so), the `DELETE` carries it in `If-Match`, so a file put
    /// there in between makes it fail; elsewhere the window between the look and the `DELETE` stays (best effort, as
    /// a delete without conditional writes).
    public func deleteFolder(_ path: String) async throws {
        guard let resources = try await session.propfind(path, depth: "1", collection: true) else { return }
        var own: DAVResource?
        for resource in resources {
            guard let names = session.relativePath(ofHref: resource.href) else { continue }
            guard names.normalized.unicodeScalars.elementsEqual(path.unicodeScalars) else {
                throw SyncAdapterError.preconditionFailed(path)  // something is in it
            }
            own = resource
        }
        guard let own else { return }
        guard own.isCollection else { throw SyncAdapterError.rejected("not a folder: \(path)") }
        var headers: [String: String] = [:]
        if profile.folderETagsDeep, profile.conditionalMatch, let etag = own.etag { headers["If-Match"] = etag }
        let response = try await session.send("DELETE", path, collection: true, headers: headers)
        switch response.status {
        case 200, 202, 204, 404: return
        case 412: throw SyncAdapterError.preconditionFailed(path)
        default: throw WebDAVSession.failure(response, "DELETE", path: path)
        }
    }
}

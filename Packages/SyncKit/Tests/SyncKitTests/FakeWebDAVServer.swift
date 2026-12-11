import Foundation

@testable import SyncKit

/// A WebDAV server in the process, as a ``WebDAVTransport``. Its quirks are switches, so the adapter can be
/// tested against the behaviors measured in ADR 0003 (strong ETags like Nextcloud and rclone, no ETags like nginx,
/// conditions ignored like rclone and nginx) without a network.
final class FakeWebDAVServer: WebDAVTransport, @unchecked Sendable {
    struct Quirks: Sendable {
        var etags = true
        /// `If-Match` and `If-None-Match` are honored (412), otherwise silently ignored.
        var honorsConditions = true
        var putReturnsETag = true
        var folderETags = false
        var allowsInfinity = false
        /// Required `Authorization` header value; other requests get 401.
        var requiredAuthorization: String?
        var extraOptionsHeaders: [String: String] = [:]
        /// Files changed within the same logical second get a weak ETag (like Apache).
        var weakETagsForFreshFiles = false
        /// The ETag is `"<size>-<second of the last write>"`, as Apache `mod_dav` makes it on some file systems:
        /// two different files of the same size written within one second get the same ETag.
        var sizeAndSecondETags = false
    }

    private struct File {
        var data: Data
        var etag: Int
        var modified: Int
    }

    private let lock = NSLock()
    private var files: [String: File] = [:]
    private var folders: Set<String> = [""]
    private var counter = 0
    private var clockSeconds = 1_800_000_000
    private let basePath: String
    var quirks: Quirks
    private(set) var requests: [WebDAVRequest] = []
    /// Called for every request; returning true makes it fail with a network error before it is applied.
    var failBefore: (@Sendable (WebDAVRequest) -> Bool)?

    private let testClock: TestClock?

    /// With a `clock`, the server's time (modification times, ETags by seconds, the `Date` header) follows it.
    init(basePath: String = "/dav/vault/", quirks: Quirks = Quirks(), clock: TestClock? = nil) {
        self.basePath = basePath
        self.quirks = quirks
        testClock = clock
    }

    private var now: Int { testClock.map { Int($0.now) } ?? clockSeconds }

    // MARK: Test access

    func advanceClock(_ seconds: Int) {
        lock.lock()
        clockSeconds += seconds
        lock.unlock()
    }

    func fileData(_ path: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return files[path]?.data
    }

    func filePaths() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return files.keys.sorted()
    }

    func recordedRequests() -> [WebDAVRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    // MARK: Transport

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        if failBefore?(request) == true { throw SyncAdapterError.network("fake network failure") }
        var response = handle(request)
        response.headers["date"] = httpDate(now)
        return response
    }

    private func handle(_ request: WebDAVRequest) -> WebDAVResponse {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        if let required = quirks.requiredAuthorization, request.headers["Authorization"] != required {
            return WebDAVResponse(status: 401)
        }
        guard let path = relative(request.url) else { return WebDAVResponse(status: 404) }
        let key = path.hasSuffix("/") ? String(path.dropLast()) : path
        switch request.method {
        case "OPTIONS":
            var headers = ["dav": "1, 2"]
            for (name, value) in quirks.extraOptionsHeaders { headers[name.lowercased()] = value }
            return WebDAVResponse(status: 200, headers: headers)
        case "PROPFIND": return propfind(key, request)
        case "GET":
            guard let file = files[key] else { return WebDAVResponse(status: 404) }
            var headers = etagHeader(file)
            headers["last-modified"] = httpDate(file.modified)
            return WebDAVResponse(status: 200, headers: headers, body: file.data)
        case "PUT": return put(key, request)
        case "DELETE": return delete(key, request)
        case "MKCOL":
            if folders.contains(key) || files[key] != nil { return WebDAVResponse(status: 405) }
            guard folders.contains(parent(key)) else { return WebDAVResponse(status: 409) }
            folders.insert(key)
            return WebDAVResponse(status: 201)
        case "MOVE": return move(key, request)
        default: return WebDAVResponse(status: 405)
        }
    }

    // MARK: Methods

    private func put(_ key: String, _ request: WebDAVRequest) -> WebDAVResponse {
        guard folders.contains(parent(key)), !folders.contains(key) else { return WebDAVResponse(status: 409) }
        let existing = files[key]
        if quirks.honorsConditions {
            if request.headers["If-None-Match"] == "*", existing != nil { return WebDAVResponse(status: 412) }
            if let match = request.headers["If-Match"] {
                guard let existing, quoted(existing) == match else { return WebDAVResponse(status: 412) }
            }
        }
        counter += 1
        let file = File(data: request.body ?? Data(), etag: counter, modified: now)
        files[key] = file
        var headers: [String: String] = [:]
        if quirks.putReturnsETag { headers = etagHeader(file) }
        return WebDAVResponse(status: existing == nil ? 201 : 204, headers: headers)
    }

    private func delete(_ key: String, _ request: WebDAVRequest) -> WebDAVResponse {
        if let file = files[key] {
            if quirks.honorsConditions, let match = request.headers["If-Match"], quoted(file) != match {
                return WebDAVResponse(status: 412)
            }
            files[key] = nil
            return WebDAVResponse(status: 204)
        }
        if folders.contains(key), !key.isEmpty {
            files = files.filter { !$0.key.hasPrefix(key + "/") }
            folders = folders.filter { $0 != key && !$0.hasPrefix(key + "/") }
            return WebDAVResponse(status: 204)
        }
        return WebDAVResponse(status: 404)
    }

    private func move(_ key: String, _ request: WebDAVRequest) -> WebDAVResponse {
        guard let destinationText = request.headers["Destination"], let url = URL(string: destinationText),
            let destination = relative(url)
        else { return WebDAVResponse(status: 400) }
        guard let file = files[key] else { return WebDAVResponse(status: 404) }
        guard folders.contains(parent(destination)) else { return WebDAVResponse(status: 409) }
        if files[destination] != nil || folders.contains(destination) {
            return WebDAVResponse(status: request.headers["Overwrite"] == "F" ? 412 : 204)
        }
        files[key] = nil
        files[destination] = file  // MOVE keeps the ETag (ADR 0003)
        return WebDAVResponse(status: 201)
    }

    private func propfind(_ key: String, _ request: WebDAVRequest) -> WebDAVResponse {
        let depth = request.headers["Depth"] ?? "infinity"
        if depth == "infinity" && !quirks.allowsInfinity { return WebDAVResponse(status: 403) }
        let isFolder = folders.contains(key)
        guard isFolder || files[key] != nil else { return WebDAVResponse(status: 404) }
        var entries: [(String, Bool)] = [(key, isFolder)]
        if isFolder && depth != "0" {
            let prefix = key.isEmpty ? "" : key + "/"
            let children =
                files.keys.filter { $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }.map {
                    ($0, false)
                }
                + folders.filter { !$0.isEmpty && $0.hasPrefix(prefix) && !$0.dropFirst(prefix.count).contains("/") }
                .map { ($0, true) }
            entries += children.sorted { $0.0 < $1.0 }
        }
        var xml = "<?xml version=\"1.0\"?>\n<D:multistatus xmlns:D=\"DAV:\">\n"
        for (path, folder) in entries {
            let href = basePath + Self.encodeKeepingForm(path) + (folder && !path.isEmpty ? "/" : "")
            xml += "<D:response><D:href>\(href)</D:href><D:propstat><D:prop>"
            if folder {
                xml += "<D:resourcetype><D:collection/></D:resourcetype>"
                if quirks.folderETags { xml += "<D:getetag>\"dir-\(folderToken(path))\"</D:getetag>" }
            } else if let file = files[path] {
                xml += "<D:resourcetype/>"
                if quirks.etags { xml += "<D:getetag>\(quoted(file))</D:getetag>" }
                xml += "<D:getcontentlength>\(file.data.count)</D:getcontentlength>"
                xml += "<D:getlastmodified>\(httpDate(file.modified))</D:getlastmodified>"
            }
            xml += "</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>"
            // Like real servers: a block for properties that do not exist, with empty values.
            xml += "<D:propstat><D:prop><D:getetag/></D:prop><D:status>HTTP/1.1 404 Not Found</D:status></D:propstat>"
            xml += "</D:response>\n"
        }
        xml += "</D:multistatus>"
        return WebDAVResponse(status: 207, headers: ["content-type": "application/xml"], body: Data(xml.utf8))
    }

    // MARK: Helpers

    /// Percent-encoding that keeps the spelling (no NFC), like a server that stores names as it got them.
    private static func encodeKeepingForm(_ path: String) -> String {
        var allowed = CharacterSet.alphanumerics.subtracting(CharacterSet(charactersIn: "\u{0080}"..<"\u{10FFFF}"))
        allowed.insert(charactersIn: "-._~/")
        return path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path
    }

    private func relative(_ url: URL) -> String? {
        let path = url.path.removingPercentEncoding ?? url.path
        guard path.hasPrefix(basePath) || path + "/" == basePath else { return nil }
        return String(path.dropFirst(min(basePath.count, path.count)))
    }

    private func parent(_ key: String) -> String {
        guard let index = key.lastIndex(of: "/") else { return "" }
        return String(key[..<index])
    }

    private func quoted(_ file: File) -> String {
        let value = quirks.sizeAndSecondETags ? "\"\(file.data.count)-\(file.modified)\"" : "\"\(file.etag)\""
        return quirks.weakETagsForFreshFiles && file.modified == now ? "W/" + value : value
    }

    private func etagHeader(_ file: File) -> [String: String] {
        quirks.etags ? ["etag": quoted(file)] : [:]
    }

    private func folderToken(_ path: String) -> Int {
        files.filter { path.isEmpty || $0.key.hasPrefix(path + "/") }.map(\.value.etag).max() ?? 0
    }

    private func httpDate(_ seconds: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: Date(timeIntervalSince1970: Double(seconds)))
    }
}

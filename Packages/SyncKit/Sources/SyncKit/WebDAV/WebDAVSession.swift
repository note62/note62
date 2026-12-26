import Foundation

/// Request building and answer decoding shared by the adapter and the capability probe.
struct WebDAVSession: Sendable {
    let baseURL: URL  // always ends with "/"
    let credentials: any WebDAVCredentialProvider
    let transport: any WebDAVTransport
    /// Headers added to every request (an access gateway in front of the server may want its own); they never
    /// replace `Authorization`.
    let extraHeaders: [String: String]
    /// The pause before a request is repeated after a `503` with `Retry-After` (injected so that tests do not wait).
    let sleep: @Sendable (TimeInterval) async -> Void

    /// A busy server (`503` with `Retry-After`, as the encrypted transport of `note62d` answers when it is sealing
    /// other files) is asked again this many times; then the answer is a failure as before.
    static let busyRetries = 2
    /// The longest pause taken from `Retry-After`, in seconds.
    static let longestRetryPause: TimeInterval = 5

    init(
        baseURL: URL, credentials: any WebDAVCredentialProvider, transport: any WebDAVTransport,
        extraHeaders: [String: String] = [:],
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.sleep = sleep
        self.extraHeaders = CustomHeaders.sendable(extraHeaders)
        var text = baseURL.absoluteString
        if !text.hasSuffix("/") { text += "/" }
        self.baseURL = URL(string: text) ?? baseURL
        self.credentials = credentials
        self.transport = transport
    }

    /// Percent-encodes a vault path folder by folder. Everything but unreserved characters is encoded
    /// (`+ # % & ? ;` and so on), so a name is never read as part of the URL syntax; non-ASCII scalars are
    /// encoded as UTF-8 of the NFC form (what the adapter sends and compares, ADR 0003 point 7).
    static func encode(_ path: String, normalizing: Bool = true) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        // `alphanumerics` contains non-ASCII letters, which the servers accept unencoded, but a fully
        // percent-encoded form is the safest: encode every scalar above ASCII.
        return (normalizing ? path.precomposedStringWithCanonicalMapping : path)
            .split(separator: "/", omittingEmptySubsequences: false)
            .map { component in
                var output = ""
                for scalar in component.unicodeScalars {
                    if scalar.isASCII, allowed.contains(scalar) {
                        output.unicodeScalars.append(scalar)
                    } else {
                        for byte in String(scalar).utf8 { output += String(format: "%%%02X", byte) }
                    }
                }
                return output
            }
            .joined(separator: "/")
    }

    /// A value for a query: everything but unreserved characters percent-encoded.
    static func encodeQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    /// URL of a file or (with `collection`) a folder; folders always get the trailing slash.
    func url(_ path: String, collection: Bool = false, query: String? = nil, normalizing: Bool = true) -> URL {
        var text = baseURL.absoluteString + Self.encode(path, normalizing: normalizing)
        if collection && !text.hasSuffix("/") { text += "/" }
        if let query { text += "?" + query }
        return URL(string: text) ?? baseURL
    }

    /// The headers of a request: the ones it sets itself, the headers of the gateway and the credential.
    func allHeaders(_ headers: [String: String] = [:]) async throws -> [String: String] {
        var allHeaders = headers
        // A gateway header never replaces one the request sets itself (`If-Match`, `Destination`, `Depth` ...), under
        // whatever spelling of the name, and never the `Authorization` of the account.
        let set = Set(headers.keys.map { $0.lowercased() } + ["authorization"])
        for (name, value) in extraHeaders where !set.contains(name.lowercased()) { allHeaders[name] = value }
        if let credential = try await credentials.credential() { allHeaders["Authorization"] = credential.headerValue }
        return allHeaders
    }

    func send(
        _ method: String, _ path: String, collection: Bool = false, query: String? = nil,
        headers: [String: String] = [:], body: Data? = nil, normalizing: Bool = true
    ) async throws -> WebDAVResponse {
        var retries = 0
        while true {
            let response = try await transport.send(
                WebDAVRequest(
                    method: method, url: url(path, collection: collection, query: query, normalizing: normalizing),
                    headers: try await allHeaders(headers), body: body))
            if response.status == 401 { throw SyncAdapterError.unauthorized }
            // The server did not touch the request (it was busy): ask again, a little later, not for ever.
            if response.status == 503, retries < Self.busyRetries, let pause = Self.retryAfter(response) {
                retries += 1
                await sleep(pause)
                continue
            }
            return response
        }
    }

    /// The pause a `Retry-After` of seconds asks for, at most ``longestRetryPause``; `nil` without one (a date is
    /// not used).
    static func retryAfter(_ response: WebDAVResponse) -> TimeInterval? {
        guard let value = response.headers["retry-after"],
            let seconds = Int(value.trimmingCharacters(in: .whitespaces)),
            seconds >= 0
        else { return nil }
        return min(TimeInterval(seconds), longestRetryPause)
    }

    /// Path of a `href` relative to the base URL, decoded, without the trailing slash: as the server spells it
    /// (`raw`) and in NFC. `nil` when the `href` lies outside the base.
    func relativePath(ofHref href: String) -> (raw: String, normalized: String)? {
        let decodedPath: String
        if let components = URLComponents(string: href), components.host != nil {
            decodedPath = components.percentEncodedPath.removingPercentEncoding ?? components.path
        } else {
            let withoutQuery = href.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)[0]
            decodedPath = String(withoutQuery).removingPercentEncoding ?? String(withoutQuery)
        }
        let basePath = baseURL.path  // already percent-decoded, decoding it again would change `%25` names
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        func strip(_ path: String, _ prefix: String) -> String? {
            let withSlash = path.hasSuffix("/") ? path : path + "/"
            guard withSlash.hasPrefix(prefix) else { return nil }
            var relative = String(path.dropFirst(min(prefix.count, path.count)))
            while relative.hasSuffix("/") { relative.removeLast() }
            return relative
        }
        if let raw = strip(decodedPath, prefix) { return (raw, raw.precomposedStringWithCanonicalMapping) }
        // The server may spell the base folder in another normalization than the configured URL.
        guard
            let normalized = strip(
                decodedPath.precomposedStringWithCanonicalMapping, prefix.precomposedStringWithCanonicalMapping)
        else { return nil }
        return (normalized, normalized)
    }

    /// Maps an unexpected HTTP status to an error. Never includes headers, so no secret can leak.
    static func failure(_ response: WebDAVResponse, _ operation: String, path: String) -> SyncAdapterError {
        switch response.status {
        case 401: return .unauthorized
        case 404: return .notFound(path)
        case 412: return .preconditionFailed(path)
        case 413, 507: return .tooLarge(path)
        case 400..<500 where ![408, 429].contains(response.status):
            return .rejected("\(operation): HTTP \(response.status)")  // this request only (403, 409, 423 ...)
        default: return .server("\(operation): HTTP \(response.status)")
        }
    }

    /// RFC 1123 date as in `Date` and `Last-Modified` headers.
    static func parseHTTPDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.date(from: text)
    }

    /// The `Last-Modified` of an answer, seconds since 1970.
    static func lastModified(_ headers: [String: String]) -> Double? {
        headers["last-modified"].flatMap(parseHTTPDate)?.timeIntervalSince1970
    }

    static let propfindBody = Data(
        """
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getetag/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>
        """.utf8)

    /// `PROPFIND` with an explicit `Depth` (servers differ without it). `nil` when the resource does not exist.
    /// `normalizing: false` addresses the name as the server spells it (a name in NFD).
    func propfind(
        _ path: String, depth: String, collection: Bool, normalizing: Bool = true
    ) async throws -> [DAVResource]? {
        let response = try await send(
            "PROPFIND", path, collection: collection,
            headers: ["Depth": depth, "Content-Type": "application/xml; charset=utf-8"], body: Self.propfindBody,
            normalizing: normalizing)
        switch response.status {
        case 207:
            let observed = response.headers["date"].flatMap(Self.parseHTTPDate)
            var resources: [DAVResource] = []
            for var resource in try WebDAVMultistatus.parse(response.body) {
                if let status = resource.failureStatus {
                    // A refused resource (403, 5xx ...) is not an empty file and not an absent one: stop, so no
                    // listing claims to be complete without it. A resource that is gone (404) is just not there.
                    if status == 404 { continue }
                    if status == 401 { throw SyncAdapterError.unauthorized }
                    throw SyncAdapterError.server("PROPFIND: HTTP \(status) for \(resource.href)")
                }
                resource.observed = observed
                resources.append(resource)
            }
            return resources
        case 404: return nil
        case 301, 302, 307, 308:
            // The transport never follows redirects. A file path that answers with one is a folder asked for
            // without "/" (Apache): not a file. A redirected collection is not evidence of absence: a failure.
            if collection { throw SyncAdapterError.server("PROPFIND: unexpected redirect (HTTP \(response.status))") }
            return nil
        default: throw Self.failure(response, "PROPFIND", path: path)
        }
    }

    /// Creates the folder and its missing parents (`MKCOL`: 201 created, 405 exists, 409 missing parent).
    func ensureFolder(_ path: String) async throws {
        var current = ""
        for component in path.split(separator: "/") {
            current = current.isEmpty ? String(component) : current + "/" + component
            let response = try await send("MKCOL", current, collection: true)
            switch response.status {
            case 201, 405, 200, 204: continue
            case 301, 302, 307, 308: continue  // exists (Apache redirects to the canonical URL)
            default: throw Self.failure(response, "MKCOL", path: current)
            }
        }
    }
}

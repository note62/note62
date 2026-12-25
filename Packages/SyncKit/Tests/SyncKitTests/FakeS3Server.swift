import Foundation

@testable import SyncKit

/// An S3 service in the process, as a ``WebDAVTransport``: object store, `ListObjectsV2` with pages, conditions,
/// `CopyObject` and a check of the AWS Signature V4 of every request (recomputed from the request as it was sent,
/// so a mismatch between what is signed and what is sent shows up). Quirks are switches, so the adapter can be
/// tested against services with fewer features (conditions ignored, no conditional delete or copy).
final class FakeS3Server: WebDAVTransport, @unchecked Sendable {
    struct Quirks: Sendable {
        /// `PutObject` honors `If-Match` and `If-None-Match`, otherwise they are ignored.
        var honorsPutConditions = true
        var honorsDeleteCondition = true
        var honorsCopyCondition = true
        /// Objects per page of a listing.
        var pageSize = 1000
        /// The next `CopyObject` answers 200 with an error in the body (S3 does that).
        var copyFailsInBody = false
        /// A service that ignores `encoding-type=url`.
        var ignoresEncodingType = false
    }

    struct Object {
        var data: Data
        var etag: String
        var sha256: String?
    }

    static let accessKey = "AKIAIOSFODNN7EXAMPLE"
    static let secretKey = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"

    private let lock = NSLock()
    private var objects: [String: Object] = [:]
    private let configuration: S3Configuration
    var quirks: Quirks
    private(set) var requests: [WebDAVRequest] = []
    /// Called for every request; returning true makes it fail with a network error before it is applied.
    var failBefore: (@Sendable (WebDAVRequest) -> Bool)?
    /// Answers every request with this status (and an error body) when set.
    var forcedStatus: (status: Int, code: String)?
    /// Answers every listing with this body when set.
    var forcedListing: Data?

    init(configuration: S3Configuration, quirks: Quirks = Quirks()) {
        self.configuration = configuration
        self.quirks = quirks
    }

    // MARK: Test access

    func put(_ key: String, _ data: Data) {
        lock.lock()
        objects[key] = Object(data: data, etag: Self.etag(data), sha256: nil)
        lock.unlock()
    }

    func remove(_ key: String) {
        lock.lock()
        objects[key] = nil
        lock.unlock()
    }

    func data(_ key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return objects[key]?.data
    }

    func metadataHash(_ key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return objects[key]?.sha256
    }

    func keys() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return objects.keys.sorted()
    }

    func recordedRequests() -> [WebDAVRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }

    private static func etag(_ data: Data) -> String { "\"" + ContentHash.sha256Hex(data).prefix(32) + "\"" }

    // MARK: Transport

    func send(_ request: WebDAVRequest) async throws -> WebDAVResponse {
        if failBefore?(request) == true { throw SyncAdapterError.network("fake network failure") }
        return handle(request)
    }

    private func handle(_ request: WebDAVRequest) -> WebDAVResponse {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        if let forced = forcedStatus { return error(forced.status, forced.code) }
        if let denied = authenticate(request) { return denied }
        guard let key = objectKey(request.url) else { return error(404, "NoSuchBucket") }
        let query = queryItems(request.url)
        switch request.method {
        case "GET" where key.isEmpty:
            if let forcedListing { return WebDAVResponse(status: 200, body: forcedListing) }
            return list(query)
        case "GET":
            guard let object = objects[key] else { return error(404, "NoSuchKey") }
            return WebDAVResponse(status: 200, headers: headers(object), body: object.data)
        case "HEAD":
            guard let object = objects[key] else { return WebDAVResponse(status: 404) }
            var headers = headers(object)
            headers["content-length"] = String(object.data.count)
            return WebDAVResponse(status: 200, headers: headers)
        case "PUT":
            return request.headers["x-amz-copy-source"] != nil ? copy(key, request) : put(key, request)
        case "DELETE": return delete(key, request)
        default: return error(405, "MethodNotAllowed")
        }
    }

    private func headers(_ object: Object) -> [String: String] {
        var result = ["etag": object.etag, "server": "FakeS3"]
        if let hash = object.sha256 { result["x-amz-meta-sha256"] = hash }
        return result
    }

    private func error(_ status: Int, _ code: String) -> WebDAVResponse {
        let body =
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Error><Code>\(code)</Code><Message>secret \(Self.secretKey)</Message></Error>"
        return WebDAVResponse(status: status, body: Data(body.utf8))
    }

    // MARK: Keys and signature

    /// The object key of a request (without the vault prefix handling: the full key), `nil` for another bucket.
    private func objectKey(_ url: URL) -> String? {
        let path = (url.path(percentEncoded: false))
        var rest = Substring(path)
        if configuration.addressing == .pathStyle {
            let bucketPath = "/" + configuration.bucket
            guard path == bucketPath || path.hasPrefix(bucketPath + "/") else { return nil }
            rest = rest.dropFirst(bucketPath.count)
        } else if !(url.host ?? "").hasPrefix(configuration.bucket + ".") {
            return nil
        }
        if rest.hasPrefix("/") { rest = rest.dropFirst() }
        return String(rest)
    }

    private func queryItems(_ url: URL) -> [(name: String, value: String)] {
        guard let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery else {
            return []
        }
        return query.split(separator: "&").map { part in
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (
                name: String(pair[0]).removingPercentEncoding ?? "",
                value: pair.count > 1 ? (String(pair[1]).removingPercentEncoding ?? "") : ""
            )
        }
    }

    /// Checks the `Authorization` header the way S3 does; `nil` when the request is fine.
    private func authenticate(_ request: WebDAVRequest) -> WebDAVResponse? {
        guard let authorization = request.headers["Authorization"] else { return error(403, "AccessDenied") }
        let fields = authorization.dropFirst("AWS4-HMAC-SHA256 ".count).split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        func value(_ name: String) -> String? {
            fields.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
        }
        guard let credential = value("Credential"), let signedNames = value("SignedHeaders"),
            let signature = value("Signature"), credential.hasPrefix(Self.accessKey + "/")
        else { return error(403, "InvalidAccessKeyId") }
        let lower = Dictionary(uniqueKeysWithValues: request.headers.map { ($0.key.lowercased(), $0.value) })
        guard let amzDate = lower["x-amz-date"], let date = Self.parseAmzDate(amzDate),
            lower["x-amz-content-sha256"] == ContentHash.sha256Hex(request.body ?? Data())
        else { return error(403, "XAmzContentSHA256Mismatch") }
        var signed: [String: String] = [:]
        for name in signedNames.split(separator: ";").map(String.init) {
            if name == "host" {
                let port = request.url.port.map { ":\($0)" } ?? ""
                signed[name] = (request.url.host ?? "") + port
            } else if let header = lower[name] {
                signed[name] = header
            } else {
                return error(403, "SignatureDoesNotMatch")  // signed a header that was not sent
            }
        }
        let path = URLComponents(url: request.url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        let signedRequest = SigV4.Request(
            method: request.method, path: path, query: queryItems(request.url), headers: signed,
            payloadHash: lower["x-amz-content-sha256"] ?? "")
        let expected = SigV4.authorization(
            accessKey: Self.accessKey, secret: Self.secretKey,
            scope: SigV4.Scope(date: date, region: configuration.region, service: "s3"), request: signedRequest)
        return expected.hasSuffix("Signature=" + signature) && expected.contains("SignedHeaders=" + signedNames + ",")
            ? nil : error(403, "SignatureDoesNotMatch")
    }

    private static func parseAmzDate(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter.date(from: text)
    }

    // MARK: Operations

    private func list(_ query: [(name: String, value: String)]) -> WebDAVResponse {
        func param(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let prefix = param("prefix") ?? ""
        let encode = param("encoding-type") == "url" && !quirks.ignoresEncodingType
        func text(_ value: String) -> String {
            let raw =
                encode ? S3Encoding.encode(value, keepSlash: true).replacingOccurrences(of: "%20", with: "+") : value
            return raw.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }
        let all = objects.keys.filter { $0.hasPrefix(prefix) }.sorted()
        let start = param("continuation-token").flatMap { Int($0.dropFirst("page-".count)) } ?? 0
        let limit = min(quirks.pageSize, param("max-keys").flatMap { Int($0) } ?? quirks.pageSize)
        let page = all.dropFirst(start).prefix(limit)
        let truncated = start + page.count < all.count
        var xml =
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><ListBucketResult xmlns=\"http://s3.amazonaws.com/doc/2006-03-01/\">"
        xml += "<Name>\(configuration.bucket)</Name><Prefix>\(text(prefix))</Prefix><KeyCount>\(page.count)</KeyCount>"
        if encode { xml += "<EncodingType>url</EncodingType>" }
        xml += "<IsTruncated>\(truncated)</IsTruncated>"
        if truncated { xml += "<NextContinuationToken>page-\(start + page.count)</NextContinuationToken>" }
        for key in page {
            guard let object = objects[key] else { continue }
            xml += "<Contents><Key>\(text(key))</Key><LastModified>2026-12-11T10:00:00.000Z</LastModified>"
            xml += "<ETag>\(object.etag.replacingOccurrences(of: "\"", with: "&quot;"))</ETag>"
            xml += "<Size>\(object.data.count)</Size><StorageClass>STANDARD</StorageClass></Contents>"
        }
        xml += "</ListBucketResult>"
        return WebDAVResponse(status: 200, body: Data(xml.utf8))
    }

    private func put(_ key: String, _ request: WebDAVRequest) -> WebDAVResponse {
        let existing = objects[key]
        if quirks.honorsPutConditions {
            if request.headers["If-None-Match"] == "*", existing != nil { return error(412, "PreconditionFailed") }
            if let match = request.headers["If-Match"] {
                guard let existing else { return error(404, "NoSuchKey") }
                guard existing.etag == match else { return error(412, "PreconditionFailed") }
            }
        }
        let data = request.body ?? Data()
        let object = Object(data: data, etag: Self.etag(data), sha256: request.headers["x-amz-meta-sha256"])
        objects[key] = object
        return WebDAVResponse(status: 200, headers: ["etag": object.etag, "server": "FakeS3"])
    }

    private func copy(_ key: String, _ request: WebDAVRequest) -> WebDAVResponse {
        if quirks.copyFailsInBody {
            quirks.copyFailsInBody = false
            return WebDAVResponse(status: 200, body: error(500, "InternalError").body)
        }
        let source = (request.headers["x-amz-copy-source"] ?? "").removingPercentEncoding ?? ""
        let sourceKey = String(source.dropFirst("/\(configuration.bucket)/".count))
        guard let object = objects[sourceKey] else { return error(404, "NoSuchKey") }
        if quirks.honorsCopyCondition, request.headers["If-None-Match"] == "*", objects[key] != nil {
            return error(412, "PreconditionFailed")
        }
        if quirks.honorsCopyCondition, let match = request.headers["x-amz-copy-source-if-match"], object.etag != match {
            return error(412, "PreconditionFailed")
        }
        objects[key] = object
        let etag = object.etag.replacingOccurrences(of: "\"", with: "&quot;")
        let xml = "<?xml version=\"1.0\"?><CopyObjectResult><ETag>\(etag)</ETag></CopyObjectResult>"
        return WebDAVResponse(status: 200, body: Data(xml.utf8))
    }

    private func delete(_ key: String, _ request: WebDAVRequest) -> WebDAVResponse {
        if quirks.honorsDeleteCondition, let match = request.headers["If-Match"] {
            guard let existing = objects[key] else { return error(404, "NoSuchKey") }
            guard existing.etag == match else { return error(412, "PreconditionFailed") }
        }
        objects[key] = nil
        return WebDAVResponse(status: 204)
    }
}

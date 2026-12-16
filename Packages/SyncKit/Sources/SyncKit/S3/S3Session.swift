import Foundation

/// Building, signing and sending of S3 requests, shared by the adapter and the capability probe. The HTTP
/// transport is the one of the WebDAV adapter (``WebDAVTransport``: plain HTTP, no redirects).
struct S3Session: Sendable {
    let configuration: S3Configuration
    let credentials: any S3CredentialProvider
    let transport: any WebDAVTransport
    let now: @Sendable () -> Date

    /// The object key of a vault path: prefix, then the path in NFC.
    func key(_ path: String) -> String {
        let name = path.precomposedStringWithCanonicalMapping
        return configuration.prefix.isEmpty ? name : configuration.prefix + "/" + name
    }

    /// The object key of a name as the server spells it (not normalized): only for what addresses a name that is not
    /// in NFC (``S3Adapter/removeUnaddressableName(_:)``).
    func rawKey(_ name: String) -> String {
        configuration.prefix.isEmpty ? name : configuration.prefix + "/" + name
    }

    /// Sends a request signed with the current credential (unsigned for an anonymous account). `key` is the full
    /// object key, `nil` for the bucket. 401 and 403 are an authentication failure (``SyncAdapterError/unauthorized``).
    func send(
        _ method: String, key: String? = nil, query: [(name: String, value: String)] = [],
        headers: [String: String] = [:], body: Data? = nil, normalizingKey: Bool = true
    ) async throws -> WebDAVResponse {
        guard
            let target = configuration.target(
                key: key, query: S3Encoding.query(query), normalizingKey: normalizingKey)
        else {
            throw SyncAdapterError.server("invalid S3 endpoint")
        }
        var allHeaders = headers
        if let credential = try await credentials.credential() {
            let scope = SigV4.Scope(date: now(), region: configuration.region, service: "s3")
            let payloadHash = ContentHash.sha256Hex(body ?? Data())
            allHeaders["x-amz-date"] = scope.amzDate
            allHeaders["x-amz-content-sha256"] = payloadHash
            if let token = credential.sessionToken { allHeaders["x-amz-security-token"] = token }
            var signed = allHeaders
            signed["host"] = target.host  // sent by the transport itself
            allHeaders["Authorization"] = SigV4.authorization(
                accessKey: credential.accessKeyID, secret: credential.secretAccessKey, scope: scope,
                request: SigV4.Request(
                    method: method, path: target.path, query: query, headers: signed, payloadHash: payloadHash))
        }
        let response = try await transport.send(
            WebDAVRequest(method: method, url: target.url, headers: allHeaders, body: body))
        if response.status == 401 || response.status == 403 { throw SyncAdapterError.unauthorized }
        return response
    }

    /// Maps an unexpected answer to an error. Names the S3 error code, never headers or the message of the
    /// answer (it may repeat parts of the request), so no secret can leak.
    static func failure(_ response: WebDAVResponse, _ operation: String, path: String) -> SyncAdapterError {
        let code = S3XML.errorCode(response.body)
        switch (response.status, code) {
        case (_, "NoSuchBucket"): return .notFound("bucket")
        case (404, _): return .notFound(path)
        case (412, _), (409, "ConditionalRequestConflict"): return .preconditionFailed(path)
        case (413, _), (_, "EntityTooLarge"): return .tooLarge(path)
        case (400..<500, _) where ![408, 429].contains(response.status):
            return .rejected("\(operation): HTTP \(response.status)" + (code.map { " \($0)" } ?? ""))
        default: return .server("\(operation): HTTP \(response.status)" + (code.map { " \($0)" } ?? ""))
        }
    }

    /// `ETag` as a quoted string (S3 sends it quoted; some compatible services do not).
    static func quoted(_ etag: String) -> String {
        if etag.hasPrefix("\"") || etag.hasPrefix("W/") { return etag }
        return "\"" + etag + "\""
    }

    /// `x-amz-meta-sha256` when it is a SHA-256 in hex.
    static func contentHash(_ headers: [String: String]) -> String? {
        guard let value = headers["x-amz-meta-sha256"]?.lowercased(), value.count == 64,
            value.allSatisfy({ $0.isHexDigit })
        else { return nil }
        return value
    }
}

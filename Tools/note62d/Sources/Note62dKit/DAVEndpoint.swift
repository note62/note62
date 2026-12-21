import Foundation
import HTTPTypes
import Hummingbird
import MCPKit

/// The WebDAV side of `note62d` (docs/13, "Vault"): what the sync client of the app (`WebDAVAdapter` in `SyncKit`)
/// uses, and what any WebDAV client can read. Class 1: `OPTIONS`, `PROPFIND`, `GET`, `HEAD`, `PUT`, `DELETE`, `MKCOL`
/// and `MOVE`; no locks (the clients of the app do not take them, they write conditionally with `If-Match` and
/// `If-None-Match`).
///
/// **Addresses.** The vault is at `<base>/dav/` (`<base>` is empty for the vault of the `[vault]` section and
/// `/v/<name>` for every vault) and the extensions are below it, at `<base>/dav/.note62d/changes`. A client keeps one
/// base URL and builds every address from it. The addresses in answers (`href` of `PROPFIND`) are absolute paths
/// the way the client reached the server, a prefix of a reverse proxy included (see ``NoteServer``).
///
/// One endpoint belongs to one vault and shares nothing with another.
struct DAVEndpoint: Sendable {
    var store: DAVStore
    var changes: ChangeLog
    var maxRequestBytes: Int
    let version: String
    /// Features announced in `X-Note62-Features`.
    let features: [String]
    /// Called before the changes are answered: brings the log up to date with what the watcher does not report.
    var beforeChanges: (@Sendable () async -> Void)?
    /// Run before the root is listed: the versions of the folders are only as good as what the vault knows of the
    /// changes the watcher does not report, so it learns them first (see ``IgnoredPathsMonitor``).
    var beforeRootListing: (@Sendable () async -> Void)?
    /// The notifications (the WebSocket itself is served before the request gets here, see ``NoteServer``).
    var notify: NotifyEndpoint?
    /// The encrypted transport (ADR 0008): the vault is presented to the clients as an encrypted store.
    var transport: TransportMode = .off

    // MARK: Entry point

    /// - Parameters:
    ///   - path: the path below `dav`, already decoded.
    ///   - base: the address of the endpoint as the client sees it (`/v/main/dav`).
    ///   - resolveDestination: the path below `dav` of an address of this vault, nil for any other address.
    func handle(
        _ request: Request, token: AccessToken, path: String, base: String,
        resolveDestination: @Sendable (String) -> String?
    ) async -> Response {
        let method = request.method.rawValue
        // A server that has to encrypt and cannot refuses everything: it must never answer as a plain store.
        if case .locked(let reason) = transport {
            // The reason (it names paths on the server) is in the log, not on the network.
            return text(.serviceUnavailable, "The encrypted transport is locked.")
        }
        if method == "OPTIONS" { return options(encrypted: encryptedMode) }
        if Self.writeMethods.contains(method), token.permission != .write || token.writeMode == .proposals {
            // A "propose" token never changes the vault directly, and WebDAV has no way to leave a proposal.
            return text(.forbidden, "This token has only the read permission.")
        }
        let relative = path.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
        if relative == DAVStore.reservedName || relative.hasPrefix(DAVStore.reservedName + "/") {
            return await extensionRequest(relative, request, token: token)
        }
        if case .encrypted(let encrypted) = transport {
            return await handleEncrypted(request, relative: relative, base: base, transport: encrypted)
        }
        do {
            switch method {
            case "GET", "HEAD": return try await get(relative, headOnly: method == "HEAD", request)
            case "PROPFIND": return try await propfind(relative, request, base: base)
            case "PUT": return try await put(relative, request)
            case "DELETE": return try await delete(relative, request)
            case "MKCOL": return try await mkcol(relative, request)
            case "MOVE": return try await move(relative, request, resolveDestination: resolveDestination)
            default: return Response(status: .methodNotAllowed, headers: [.allow: Self.allow])
            }
        } catch let failure as DAVStore.Failure {
            return Self.response(for: failure)
        } catch {
            return text(.internalServerError, "The request failed.")
        }
    }

    static let writeMethods: Set<String> = ["PUT", "DELETE", "MKCOL", "MOVE"]
    static let allow = "OPTIONS, GET, HEAD, PUT, DELETE, PROPFIND, MKCOL, MOVE"
    /// No `MOVE` in the encrypted transport: the content is bound to its path (ADR 0008).
    static let encryptedAllow = "OPTIONS, GET, HEAD, PUT, DELETE, PROPFIND, MKCOL"

    private var encryptedMode: Bool {
        if case .encrypted = transport { return true }
        return false
    }

    func options(encrypted: Bool = false) -> Response {
        var headers = HTTPFields()
        headers[.allow] = encrypted ? Self.encryptedAllow : Self.allow
        headers[.dav] = "1"
        headers[.xNote62Server] = "note62d/\(version)"
        headers[.xNote62Features] = features.joined(separator: ", ")
        headers[.contentLength] = "0"
        return Response(status: .ok, headers: headers)
    }

    // MARK: Methods

    func get(_ path: String, headOnly: Bool, _ request: Request) async throws -> Response {
        let reader = try await store.openFile(path)
        let entry = reader.entry
        var headers = Self.headers(for: entry)
        headers[.contentType] = "application/octet-stream"
        if let condition = request.headers[.ifNoneMatch], Self.matches(condition, entry.etag) {
            reader.close()
            return Response(status: .notModified, headers: headers)
        }
        headers[.contentLength] = String(entry.size)
        if headOnly {
            reader.close()
            return Response(status: .ok, headers: headers)
        }
        // The body is read from the file piece by piece, so a large attachment does not sit in memory.
        let size = Int(entry.size)
        return Response(
            status: .ok, headers: headers,
            body: ResponseBody(contentLength: size) { writer in
                defer { reader.close() }
                var sent = 0
                while sent < size {
                    let piece = try await reader.next(min(256 * 1024, size - sent))
                    if piece.isEmpty { throw DAVStore.Failure.io("the file got shorter while it was sent") }
                    sent += piece.count
                    try await writer.write(ByteBuffer(bytes: piece))
                }
                try await writer.finish(nil)
            })
    }

    func put(_ path: String, _ request: Request) async throws -> Response {
        if let length = request.headers[.contentLength].flatMap({ Int($0) }), length > maxRequestBytes {
            return tooLarge()
        }
        let condition = Self.condition(request)
        // The path is checked before the body is read, and the body goes to a temporary file piece by piece.
        let upload = try await store.beginUpload(path)
        do {
            for try await piece in request.body {
                try await store.append(upload, Data(piece.readableBytesView), limit: maxRequestBytes)
            }
            let written = try await store.commit(upload, condition: condition)
            await changes.recordOwn([(path: written.entry.path, etag: written.entry.etag)])
            var headers = Self.headers(for: written.entry)
            headers[.contentLength] = "0"
            return Response(status: written.created ? .created : .noContent, headers: headers)
        } catch DAVStore.Failure.tooLarge {
            await store.abort(upload)
            return tooLarge()
        } catch {
            await store.abort(upload)
            throw error
        }
    }

    func delete(_ path: String, _ request: Request) async throws -> Response {
        let onlyIfEmpty = request.headers[.xNote62DeleteIfEmpty] != nil
        try await store.delete(path, condition: Self.condition(request, createOnly: false), onlyIfEmpty: onlyIfEmpty)
        await changes.recordOwn([(path: path, etag: nil)])
        return Response(status: .noContent)
    }

    func mkcol(_ path: String, _ request: Request) async throws -> Response {
        // A request with a body is not supported (RFC 4918: 415).
        if let length = request.headers[.contentLength].flatMap({ Int($0) }), length > 0 {
            return Response(status: .unsupportedMediaType)
        }
        try await store.makeFolder(path)
        await changes.recordOwn([(path: path, etag: try await store.lookup(path)?.etag)])
        return Response(status: .created, headers: [.contentLength: "0"])
    }

    private func move(
        _ path: String, _ request: Request, resolveDestination: @Sendable (String) -> String?
    ) async throws -> Response {
        // The address is handed on as it came (percent-encoded): it is decoded once, where it is resolved.
        guard let destination = request.headers[.destination],
            let encodedPath = URLComponents(string: destination)?.percentEncodedPath
        else { return text(.badGateway, "The destination is not in this vault.") }
        // No name of ours has a `/` in it: an encoded one cannot be a destination (the same answer as for the path).
        let encodedSegments = encodedPath.split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        if encodedSegments.contains(where: { $0.contains("/") || $0.contains("\0") }) {
            return text(.badRequest, "A name must not contain an encoded slash.")
        }
        guard let target = resolveDestination(encodedPath) else {
            return text(.badGateway, "The destination is not in this vault.")
        }
        let overwrite = (request.headers[.overwrite] ?? "T").uppercased() != "F"
        let destinationPath = target.split(separator: "/", omittingEmptySubsequences: true).joined(separator: "/")
        let created = try await store.move(
            from: path, to: destinationPath, overwrite: overwrite,
            condition: Self.condition(request, createOnly: false))
        await changes.recordOwn([
            (path: path, etag: try await store.lookup(path)?.etag),
            (path: destinationPath, etag: try await store.lookup(destinationPath)?.etag),
        ])
        return Response(status: created ? .created : .noContent, headers: [.contentLength: "0"])
    }

    func propfind(_ path: String, _ request: Request, base: String) async throws -> Response {
        guard let depth = Self.finiteDepth(of: request) else { return Self.infiniteDepthRefusal() }
        if path.isEmpty { await beforeRootListing?() }
        guard let entry = try await store.lookup(path) ?? (path.isEmpty ? Self.rootEntry : nil) else {
            return Response(status: .notFound)
        }
        var entries = [entry]
        if depth == "1", entry.isDirectory { entries += try await store.children(of: path) }
        var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<d:multistatus xmlns:d=\"DAV:\">\n"
        for item in entries { xml += Self.responseXML(item, base: base) }
        xml += "</d:multistatus>\n"
        var headers = HTTPFields()
        headers[.contentType] = "application/xml; charset=utf-8"
        headers[.date] = Self.httpDate(Date())
        return Response(
            status: HTTPResponse.Status(code: 207), headers: headers, body: .init(byteBuffer: ByteBuffer(string: xml)))
    }

    /// `0` or `1`; nil for `infinity` (and anything else), which would list the whole vault in one answer.
    static func finiteDepth(of request: Request) -> String? {
        let depth = (request.headers[.depth] ?? "infinity").trimmingCharacters(in: .whitespaces).lowercased()
        return depth == "0" || depth == "1" ? depth : nil
    }

    /// Refused, as RFC 4918 allows ("propfind-finite-depth").
    static func infiniteDepthRefusal() -> Response {
        Response(
            status: .forbidden, headers: [.contentType: "application/xml; charset=utf-8"],
            body: .init(
                byteBuffer: ByteBuffer(
                    string:
                        "<?xml version=\"1.0\" encoding=\"utf-8\"?><d:error xmlns:d=\"DAV:\"><d:propfind-finite-depth/></d:error>"
                )))
    }

    // MARK: Extensions

    func extensionRequest(_ path: String, _ request: Request, token: AccessToken) async -> Response {
        guard request.method == .get else { return Response(status: .methodNotAllowed, headers: [.allow: "GET"]) }
        switch path {
        case DAVStore.reservedName + "/changes":
            let since = request.uri.queryParameters.get("since")
            await beforeChanges?()
            let answer = await changes.changes(since: since)
            var paths = answer.paths
            if case .encrypted(let encrypted) = transport { paths = encrypted.wireChanges(paths) }
            let value: JSONValue = [
                "cursor": .string(answer.cursor), "paths": .array(paths.map { .string($0) }),
                "reset": .bool(answer.reset),
            ]
            return Response(
                status: .ok, headers: [.contentType: "application/json", .cacheControl: "no-store"],
                body: .init(byteBuffer: ByteBuffer(bytes: value.serialized())))
        case DAVStore.reservedName + "/notify":
            guard let notify else { return Response(status: .notFound) }
            return await notify.plainRequest(token: token)
        default:
            return Response(status: .notFound)
        }
    }

    // MARK: Helpers

    static let rootEntry = DAVStore.Entry(
        path: "", isDirectory: true, size: 0, modified: Date(timeIntervalSince1970: 0), etag: "\"root\"")

    static func condition(_ request: Request, createOnly: Bool = true) -> DAVStore.Condition {
        if let match = request.headers[.ifMatch] {
            let tags = match.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            return .matches(tags)
        }
        if createOnly, let none = request.headers[.ifNoneMatch], none.trimmingCharacters(in: .whitespaces) == "*" {
            return .createOnly
        }
        return .none
    }

    static func matches(_ condition: String, _ etag: String) -> Bool {
        condition.split(separator: ",").contains {
            let tag = $0.trimmingCharacters(in: .whitespaces)
            return tag == "*" || tag == etag || tag == "W/" + etag
        }
    }

    static func headers(for entry: DAVStore.Entry) -> HTTPFields {
        var headers = HTTPFields()
        headers[.eTag] = entry.etag
        headers[.lastModified] = httpDate(entry.modified)
        headers[.date] = httpDate(Date())
        return headers
    }

    static func response(for failure: DAVStore.Failure) -> Response {
        switch failure {
        case .notFound: Response(status: .notFound)
        case .conflict: Response(status: .conflict)
        case .notAllowed: Response(status: .methodNotAllowed, headers: [.allow: allow])
        case .preconditionFailed: Response(status: .preconditionFailed)
        case .forbidden: Response(status: .forbidden)
        case .tooLarge: Response(status: .contentTooLarge)
        case .io: Response(status: .internalServerError)
        case .busy: Response(status: .serviceUnavailable, headers: [.retryAfter: "5"])
        }
    }

    func tooLarge() -> Response {
        text(
            .contentTooLarge,
            "The request is larger than the limit of this server (\(maxRequestBytes) bytes).")
    }

    func text(_ status: HTTPResponse.Status, _ message: String) -> Response {
        Response(
            status: status, headers: [.contentType: "text/plain; charset=utf-8"],
            body: .init(byteBuffer: ByteBuffer(string: message + "\n")))
    }

    static func unauthorized() -> Response {
        var headers = HTTPFields()
        headers[.wwwAuthenticate] = "Basic realm=\"note62d\", charset=\"UTF-8\""
        headers[.contentLength] = "0"
        return Response(status: .unauthorized, headers: headers)
    }

    static func httpDate(_ date: Date) -> String { CalendarEndpoint.httpDate(date) }

    static func responseXML(_ entry: DAVStore.Entry, base: String) -> String {
        // macOS file systems ignore the normalization of a name and Foundation lists it decomposed; the clients
        // address and compare names composed (NFC), so say them that way. Linux keeps the bytes as stored.
        #if canImport(Darwin)
        let shown = entry.path.precomposedStringWithCanonicalMapping
        #else
        let shown = entry.path
        #endif
        let encoded = shown.split(separator: "/").map { encode(String($0)) }.joined(separator: "/")
        var href = base + "/" + encoded
        if entry.isDirectory && !href.hasSuffix("/") { href += "/" }
        var properties = ""
        if entry.isDirectory {
            properties += "<d:resourcetype><d:collection/></d:resourcetype>"
        } else {
            properties += "<d:resourcetype/><d:getcontentlength>\(entry.size)</d:getcontentlength>"
        }
        properties += "<d:getlastmodified>\(httpDate(entry.modified))</d:getlastmodified>"
        properties += "<d:getetag>\(escape(entry.etag))</d:getetag>"
        return """
            <d:response><d:href>\(escape(href))</d:href><d:propstat><d:prop>\(properties)</d:prop>\
            <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>

            """
    }

    /// Percent-encodes one path segment: everything but ASCII letters, digits and `-._~` (so non-ASCII names are
    /// UTF-8 escapes, which is what the client compares).
    private static let unreserved = Set("gGhHiIjJkKlLmMnNoOpPqQrRsStTuUvVwWxXyYzZ-._~".unicodeScalars)

    static func encode(_ component: String) -> String {
        var output = ""
        for byte in component.utf8 {
            let scalar = Unicode.Scalar(byte)
            let plain = byte < 128 && (scalar.properties.isASCIIHexDigit || Self.unreserved.contains(scalar))
            if plain {
                output.unicodeScalars.append(scalar)
            } else {
                output += String(format: "%%%02X", byte)
            }
        }
        return output
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

extension HTTPField.Name {
    static let xForwardedPrefix = HTTPField.Name("X-Forwarded-Prefix")!
    static let depth = HTTPField.Name("Depth")!
    static let destination = HTTPField.Name("Destination")!
    static let overwrite = HTTPField.Name("Overwrite")!
    static let dav = HTTPField.Name("DAV")!
    static let xNote62Server = HTTPField.Name("X-Note62-Server")!
    static let xNote62Features = HTTPField.Name("X-Note62-Features")!
    /// A `DELETE` with this header deletes only an empty folder (feature `delete-if-empty`, #1017).
    static let xNote62DeleteIfEmpty = HTTPField.Name("X-Note62-Delete-If-Empty")!
}

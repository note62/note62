import Foundation
import HTTPTypes
import Hummingbird
import SyncKit

/// The WebDAV endpoint in the encrypted transport mode (ADR 0008). To the client the vault is an encrypted store of
/// ADR 0007: the header `n62-vault.json` at the root, every name an encrypted token, every file in the format of
/// `EncryptedSyncAdapter`. The server opens what it gets and stores it readable, and seals what it sends, so the
/// store (and with it the index, MCP and the agents) always works on plain files. The versions are those of the
/// store, so they do not depend on the random salt of the encryption.
///
/// Only the paths, sizes and bodies differ from the plain endpoint; the rules of the store (conditions, hidden
/// folders, limits) are the same, because the same functions of the endpoint do the work.
extension DAVEndpoint {
    func handleEncrypted(
        _ request: Request, relative: String, base: String, transport: EncryptedTransport
    ) async -> Response {
        let method = request.method.rawValue
        do {
            switch transport.resolve(relative) {
            case .header:
                return try await headerRequest(method, request, base: base, transport: transport)
            case .probe(let path):
                return try await probeRequest(method, path, request, base: base, transport: transport)
            case .root:
                guard method == "PROPFIND" else { return methodNotAllowed() }
                return try await propfindEncrypted(plain: "", request, base: base, transport: transport)
            case .vault(let plain):
                return try await vaultRequest(method, plain, request, base: base, transport: transport)
            case .unknown:
                // A name that does not open is a name nobody has: a write to it is refused, the rest is not found.
                return Self.writeMethods.contains(method) && method != "DELETE"
                    ? text(.forbidden, "This is not a name of this vault.") : Response(status: .notFound)
            }
        } catch let failure as DAVStore.Failure {
            return Self.response(for: failure)
        } catch is TransportHeader.Unavailable {
            // The header is gone (`note62d encryption disable` while the server runs): nothing is given out.
            return text(.serviceUnavailable, "The encrypted transport is locked.")
        } catch {
            return text(.internalServerError, "The request failed.")
        }
    }

    /// The probe of the client: plain, small, in a folder of the server and not in the vault, and in no log of changes.
    private func probeRequest(
        _ method: String, _ path: String, _ request: Request, base: String, transport: EncryptedTransport
    ) async throws -> Response {
        var probing = self
        probing.store = transport.probeStore
        probing.changes = ChangeLog()
        probing.maxRequestBytes = 1024
        probing.transport = .off
        // Few folders and not for long: a client that makes them without end gets a refusal, not the disk.
        let folder = String(path.split(separator: "/").first ?? "")
        let creates = ["PUT", "MKCOL"].contains(method)
        if creates {
            guard transport.probeJanitor.admit(folder) else { return busy() }
            // The janitor removes old folders from the disk behind the store's back.
            transport.probeStore.folderVersions.changedEverything()
        }
        switch method {
        case "GET", "HEAD": return try await probing.get(path, headOnly: method == "HEAD", request)
        case "PROPFIND": return try await probing.propfind(path, request, base: base)
        case "PUT": return try await probing.put(path, request)
        case "DELETE": return try await probing.delete(path, request)
        case "MKCOL": return try await probing.mkcol(path, request)
        default: return methodNotAllowed()
        }
    }

    private func vaultRequest(
        _ method: String, _ plain: String, _ request: Request, base: String, transport: EncryptedTransport
    ) async throws -> Response {
        switch method {
        case "GET", "HEAD":
            return try await getEncrypted(plain, headOnly: method == "HEAD", request, transport: transport)
        case "PROPFIND": return try await propfindEncrypted(plain: plain, request, base: base, transport: transport)
        case "PUT": return try await putEncrypted(plain, request, transport: transport)
        case "DELETE": return try await delete(plain, request)
        case "MKCOL": return try await mkcol(plain, request)
        // A move would need the content sealed for the new path; the client does not use it (it announces no
        // server-side move for an encrypted store).
        default: return methodNotAllowed()
        }
    }

    private func methodNotAllowed() -> Response {
        Response(status: .methodNotAllowed, headers: [.allow: Self.encryptedAllow])
    }

    // MARK: Header

    /// The largest header a client may store (a real one is about 1 KB).
    static let maximumHeaderBytes = 64 * 1024

    private func headerRequest(
        _ method: String, _ request: Request, base: String, transport: EncryptedTransport
    ) async throws -> Response {
        switch method {
        case "GET", "HEAD":
            let (content, version) = try transport.header.read()
            var headers = Self.headers(
                for: DAVStore.Entry(
                    path: VaultHeader.fileName, isDirectory: false, size: version.size, modified: version.modified,
                    etag: version.etag))
            headers[.contentType] = "application/json"
            if let condition = request.headers[.ifNoneMatch], Self.matches(condition, version.etag) {
                return Response(status: .notModified, headers: headers)
            }
            headers[.contentLength] = String(version.size)
            if method == "HEAD" { return Response(status: .ok, headers: headers) }
            return Response(
                status: .ok, headers: headers,
                body: .init(byteBuffer: ByteBuffer(bytes: content)))
        case "PROPFIND":
            guard Self.finiteDepth(of: request) != nil else { return Self.infiniteDepthRefusal() }
            let entry = try transport.headerEntry()
            return Self.multistatus([entry], base: base)
        case "PUT":
            return try await replaceHeader(request, transport: transport)
        default:
            // The header is not deleted, moved or made a folder: a server that has it is an encrypted one.
            return text(.forbidden, "The header of the vault cannot be changed this way.")
        }
    }

    /// A client changed the password (or set a new recovery key). The server accepts the same vault only, with the
    /// key check of the key it holds, and only over the version the client saw.
    private func replaceHeader(_ request: Request, transport: EncryptedTransport) async throws -> Response {
        guard transport.headerWrites else {
            return text(.forbidden, "This server does not take a new header over the network.")
        }
        // A version the client saw: no version at all and `*` (any) are not one.
        let tags = (request.headers[.ifMatch] ?? "").split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard !tags.isEmpty, !tags.contains("*") else {
            return text(.preconditionRequired, "The header is replaced only over a version (If-Match).")
        }
        guard transport.headerLimit.allow() else {
            return Response(
                status: .tooManyRequests, headers: [.retryAfter: "60", .contentType: "text/plain; charset=utf-8"],
                body: .init(byteBuffer: ByteBuffer(string: "The header was replaced too often; try again later.\n")))
        }
        var body = Data()
        for try await piece in request.body {
            body.append(contentsOf: piece.readableBytesView)
            if body.count > Self.maximumHeaderBytes { return tooLarge() }
        }
        let accepted: VaultHeader
        do {
            accepted = try transport.cipher.acceptedReplacement(body)
        } catch {
            return text(.badRequest, "This is not a header this server accepts for its vault.")
        }
        do {
            let version = try transport.header.replace(with: accepted, matching: tags)
            await changes.record([VaultHeader.fileName])
            var headers = HTTPFields()
            headers[.eTag] = version.etag
            headers[.contentLength] = "0"
            return Response(status: .noContent, headers: headers)
        } catch TransportHeader.ReplaceFailure.versionMismatch {
            return Response(status: .preconditionFailed)
        } catch TransportHeader.ReplaceFailure.replay {
            return text(.conflict, "This header was stored before.")
        } catch TransportHeader.ReplaceFailure.recoveryRemoved {
            return text(.conflict, "The recovery key cannot be removed this way.")
        } catch TransportHeader.ReplaceFailure.unavailable {
            return text(.serviceUnavailable, "The encrypted transport is locked.")
        } catch {
            return text(.internalServerError, "The header could not be stored.")
        }
    }

    // MARK: Files

    /// Too many files are being sealed or opened at the moment (each is in memory twice): try again shortly.
    private func busy() -> Response {
        Response(
            status: .serviceUnavailable, headers: [.retryAfter: "2", .contentType: "text/plain; charset=utf-8"],
            body: .init(byteBuffer: ByteBuffer(string: "The server is busy with other files, try again shortly.\n")))
    }

    private func getEncrypted(
        _ plain: String, headOnly: Bool, _ request: Request, transport: EncryptedTransport
    ) async throws -> Response {
        let reader = try await store.openFile(plain)
        let entry = reader.entry
        var headers = Self.headers(for: entry)
        headers[.contentType] = "application/octet-stream"
        if let condition = request.headers[.ifNoneMatch], Self.matches(condition, entry.etag) {
            reader.close()
            return Response(status: .notModified, headers: headers)
        }
        let sealedSize = entry.size + VaultTransportCipher.fileOverhead
        // The file is sealed whole (one message with one tag), so it has to fit in memory: the same limit as a write.
        if headOnly {
            reader.close()
            headers[.contentLength] = String(sealedSize)
            return Response(status: .ok, headers: headers)
        }
        defer { reader.close() }
        guard entry.size <= Int64(maxRequestBytes) else { return tooLarge() }
        // The place is kept until the sealed file is sent (a slow reader holds the memory, so it holds the place).
        // The ticket gives the place back when it is let go, also when the response below is never started (the client
        // went away before the head of the answer was written): the closure holds it, and so does nothing else.
        guard let ticket = await transport.gate.acquire() else { return busy() }
        var content = Data()
        content.reserveCapacity(Int(entry.size))
        while content.count < Int(entry.size) {
            let piece = try await reader.next(min(256 * 1024, Int(entry.size) - content.count))
            if piece.isEmpty { throw DAVStore.Failure.io("the file got shorter while it was sent") }
            content.append(piece)
        }
        let sealed: Data
        do {
            sealed = try transport.cipher.seal(content, path: plain)
        } catch {
            return text(.internalServerError, "The file could not be encrypted.")
        }
        headers[.contentLength] = String(sealed.count)
        return Response(
            status: .ok, headers: headers,
            body: ResponseBody(contentLength: sealed.count) { writer in
                defer { ticket.release() }
                try await writer.write(ByteBuffer(bytes: sealed))
                try await writer.finish(nil)
            })
    }

    private func putEncrypted(
        _ plain: String, _ request: Request, transport: EncryptedTransport
    ) async throws -> Response {
        let limit = maxRequestBytes + Int(VaultTransportCipher.fileOverhead)
        if let length = request.headers[.contentLength].flatMap({ Int($0) }), length > limit { return tooLarge() }
        let condition = Self.condition(request)
        // Few bodies are read at once (each one is in memory while it comes in); the others wait a little.
        guard let place = await transport.uploads.acquire() else { return busy() }
        defer { place.release() }
        // The path is checked before the body is read, as in the plain endpoint.
        let upload = try await store.beginUpload(plain)
        do {
            // The body is read (up to the limit) before a place is taken: a slow upload holds no place of the others.
            var sealed = Data()
            for try await piece in request.body {
                sealed.append(contentsOf: piece.readableBytesView)
                if sealed.count > limit { throw DAVStore.Failure.tooLarge }
            }
            guard let ticket = await transport.gate.acquire() else {
                await store.abort(upload)
                return busy()
            }
            defer { ticket.release() }
            let content: Data
            do {
                content = try transport.cipher.open(sealed, path: plain)
            } catch {
                // Not written for this vault and this very path (or damaged on the way): nothing is stored.
                await store.abort(upload)
                return text(.badRequest, "The content does not open for this path.")
            }
            try await store.append(upload, content, limit: maxRequestBytes)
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

    // MARK: Listing

    private func propfindEncrypted(
        plain: String, _ request: Request, base: String, transport: EncryptedTransport
    ) async throws -> Response {
        guard let depth = Self.finiteDepth(of: request) else { return Self.infiniteDepthRefusal() }
        let isRoot = plain.isEmpty
        if isRoot { await beforeRootListing?() }
        guard let found = try await store.lookup(plain) ?? (isRoot ? Self.rootEntry : nil) else {
            return Response(status: .notFound)
        }
        // The folder asked for is named as the client named it; the root has no name.
        guard let shown = isRoot ? found : transport.wireEntry(found) else { return Response(status: .notFound) }
        var entries = [shown]
        if depth == "1", found.isDirectory {
            entries += try await store.children(of: plain).compactMap { transport.wireEntry($0) }
            if isRoot { entries.append(try transport.headerEntry()) }
        }
        return Self.multistatus(entries, base: base)
    }

    static func multistatus(_ entries: [DAVStore.Entry], base: String) -> Response {
        var xml = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<d:multistatus xmlns:d=\"DAV:\">\n"
        for item in entries { xml += responseXML(item, base: base) }
        xml += "</d:multistatus>\n"
        var headers = HTTPFields()
        headers[.contentType] = "application/xml; charset=utf-8"
        headers[.date] = httpDate(Date())
        return Response(
            status: HTTPResponse.Status(code: 207), headers: headers, body: .init(byteBuffer: ByteBuffer(string: xml)))
    }
}

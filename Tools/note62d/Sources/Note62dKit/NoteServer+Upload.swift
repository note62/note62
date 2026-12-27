import Foundation
import HTTPTypes
import Hummingbird
import MCPKit

/// `PUT /upload/<key>` (also `POST`; docs/13, "Nahrávací odkaz"). The key is the only secret of the request. An
/// unknown, used or expired key, and one whose token is gone, get the same answer.
extension NoteServer {
    func uploadRequest(_ request: Request, _ route: Route, client: String) async -> Response {
        guard request.method == .put || request.method == .post else { return Response(status: .notFound) }
        if route.rest.count == 1 { return await keyUpload(request, route) }
        guard let service = route.service else { return unknownUpload(client) }
        let key = route.rest[1]
        switch await uploads.claim(key, vault: service.name) {
        case .unknown:
            return unknownUpload(client)
        case .busy(let grant):
            return await refuse(service, grant, .conflict, "an upload with this link is running")
        case .full(let grant):
            var response = await refuse(service, grant, .serviceUnavailable, "too many uploads at once")
            response.headers[.retryAfter] = "10"
            return response
        case .granted(let grant):
            let allowed: @Sendable () -> Bool = { [registry] in
                registry.tokens(vault: grant.vault, scope: .mcp).contains {
                    $0.name == grant.token && $0.secret == grant.secret && $0.permission == .write
                        && $0.writeMode == .direct
                }
            }
            guard allowed() else {
                await uploads.consume(key)
                await record(service, grant, path: nil, .refused, "the token of the link is gone")
                return unknownUpload(client)
            }
            let response = await receive(request, service: service, grant: grant, stillAllowed: allowed)
            if response.status == .created {
                await uploads.consume(key)
            } else {
                await uploads.release(key)
            }
            return response
        }
    }

    func uploadKey(_ request: Request, _ service: VaultService) -> AccessToken? {
        service.uploadAuthenticator.authenticate(authorization: request.headers[.authorization])
    }

    /// `PUT /upload?name=scan.pdf` with `Authorization: Bearer <upload key>`: the file goes to the folder of the key.
    private func keyUpload(_ request: Request, _ route: Route) async -> Response {
        guard let service = route.service, let token = uploadKey(request, service), let folder = token.uploadFolder
        else { return unauthorized() }
        guard let name = request.uri.queryParameters["name"].map(String.init), !name.isEmpty else {
            return json(.badRequest, ["error": "name the file: ?name=scan.pdf"])
        }
        let slot: AttachmentSlot
        var grant: UploadGrant
        do {
            slot = try AttachmentSlot(
                name: name, note: nil, folder: folder, writes: service.writes, actor: WriteActor(name: token.name))
        } catch {
            let message = (error as? ToolError)?.message ?? "the file cannot be stored there"
            try? await service.audit.append(
                WriteAuditEntry(
                    time: Date(), token: token.name, tool: "upload", path: nil, outcome: .refused,
                    summary: WriteAuditEntry.clean(message)))
            return json(.conflict, ["error": .string(message)])
        }
        grant = UploadGrant(
            vault: service.name, token: token.name, secret: token.secret, slot: slot, expires: .distantFuture)
        let length = request.headers[.contentLength].flatMap { Int($0) }
        let wanted = min(length ?? configuration.uploads.maxBytes, configuration.uploads.maxBytes)
        guard let reservation = await uploads.reserve(wanted) else {
            var response = await refuse(service, grant, .serviceUnavailable, "too many uploads at once")
            response.headers[.retryAfter] = "10"
            return response
        }
        let response = await receive(
            request, service: service, grant: grant, note: token.uploadNote,
            stillAllowed: { [registry] in
                registry.tokens(vault: service.name, scope: .upload).contains {
                    $0.name == token.name && $0.secret == token.secret
                }
            })
        await uploads.free(reservation)
        return response
    }

    /// A refusal of an upload whose link is known: answered and in the audit log.
    private func refuse(
        _ service: VaultService, _ grant: UploadGrant, _ status: HTTPResponse.Status, _ message: String
    ) async -> Response {
        await record(service, grant, path: nil, .refused, message)
        return json(status, ["error": .string(message)])
    }

    private func unknownUpload(_ client: String) -> Response {
        recordFailure(client, .upload)
        return json(.notFound, ["error": "not found"])
    }

    private func receive(
        _ request: Request, service: VaultService, grant: UploadGrant, note: Bool = false,
        stillAllowed: @Sendable () -> Bool
    ) async -> Response {
        if let limited = admit(key: "upload:\(grant.token)", perMinute: configuration.uploads.perMinute) {
            await record(service, grant, path: nil, .refused, "too many uploads in a minute")
            return limited
        }
        do {
            try await service.audit.prepare()
        } catch {
            log("audit log is not writable: \(error)")
            return json(.serviceUnavailable, ["error": "the audit log cannot be written, nothing was stored"])
        }
        let receiver = UploadReceiver(directory: service.uploadDirectory, maxBytes: configuration.uploads.maxBytes)
        do {
            let (file, bytes) = try await receiver.receive(
                request.body, contentLength: request.headers[.contentLength].flatMap { Int($0) }, grant: grant,
                stillAllowed: stillAllowed)
            await record(service, grant, path: file.path, .applied, "stored an uploaded file (\(bytes) bytes)")
            var answer: [String: JSONValue] = [
                "path": .string(file.path), "link": .string(file.link), "bytes": .int(bytes),
            ]
            if note { answer["note"] = await makeNote(service, grant, file) }
            return json(.created, .object(answer))
        } catch let refusal as UploadReceiver.Refusal {
            await record(service, grant, path: nil, .refused, refusal.message)
            return json(HTTPResponse.Status(code: refusal.status), ["error": .string(refusal.message)])
        } catch {
            // Never the address of the request: it holds the key.
            log("an upload of token \(grant.token) failed: \(error)")
            await record(service, grant, path: nil, .failed, "internal error")
            return json(.internalServerError, ["error": "internal error"])
        }
    }

    /// The note of an uploaded file. The file is stored already, so a failure only leaves the note out.
    private func makeNote(_ service: VaultService, _ grant: UploadGrant, _ file: StoredAttachment) async -> JSONValue? {
        do {
            let path = try await grant.slot.addNote(for: file)
            await record(service, grant, path: path, .applied, "made a note for an uploaded file")
            return .string(path)
        } catch {
            log("the note of an upload of token \(grant.token) could not be made: \(error)")
            await record(service, grant, path: nil, .failed, "the note of the file could not be made")
            return nil
        }
    }

    private func record(
        _ service: VaultService, _ grant: UploadGrant, path: String?, _ outcome: WriteOutcome, _ summary: String
    ) async {
        do {
            try await service.audit.append(
                WriteAuditEntry(
                    time: Date(), token: grant.token, tool: "upload", path: path, outcome: outcome,
                    summary: WriteAuditEntry.clean(summary)))
        } catch {
            log("audit log write failed after an upload: \(error)")
        }
    }

    /// The address of the vault as the client of this request reaches it. Behind a proxy that says so the scheme is
    /// the announced one; otherwise it is `https` except on the machine itself (the server has no TLS of its own).
    func publicAddress(of request: Request, _ route: Route) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-:[]")
        guard let authority = request.head.authority, !authority.isEmpty,
            authority.lowercased().unicodeScalars.allSatisfy(allowed.contains)
        else { return route.base }
        let local = ["localhost", "127.0.0.1", "[::1]"].contains {
            authority.lowercased() == $0 || authority.lowercased().hasPrefix($0 + ":")
        }
        var scheme = local ? "http" : "https"
        let announced = HTTPField.Name("X-Forwarded-Proto").flatMap { request.headers[$0] }
        if configuration.trustForwardedHeaders, let announced, ["http", "https"].contains(announced) {
            scheme = announced
        }
        return "\(scheme)://\(authority)\(route.base)"
    }
}

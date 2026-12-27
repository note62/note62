import Foundation
import HTTPTypes
import Hummingbird
import MCPKit

/// `PUT /upload/<key>` (also `POST`; docs/13, "Nahrávací odkaz"). The key is the only secret of the request. An
/// unknown, used or expired key, and one whose token is gone, get the same answer.
extension NoteServer {
    func uploadRequest(_ request: Request, _ route: Route, client: String) async -> Response {
        guard request.method == .put || request.method == .post else { return Response(status: .notFound) }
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
        _ request: Request, service: VaultService, grant: UploadGrant,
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
            return json(.created, ["path": .string(file.path), "link": .string(file.link), "bytes": .int(bytes)])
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

import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdWebSocket
import NIOCore

extension NoteServer {
    static let acpVersionHeader = HTTPField.Name("X-Note62-ACP")!
    static let acpAgentHeader = HTTPField.Name("X-Note62-Agent")!
    static let acpEncryptionHeader = HTTPField.Name(ACPWire.encryptionHeader)!
    /// The path of the remote agent below the address of a vault (docs/08).
    static let acpPath = [DAVStore.reservedName, "acp"]

    /// The vault and the token of a request for the agent: `Authorization: Bearer` with a token that has the scope
    /// `acp` for the vault. The token is never read from the address.
    func authenticatedAgent(_ request: Request, _ route: Route) -> (VaultService, AccessToken)? {
        guard let service = route.service,
            let token = service.acpAuthenticator.authenticate(authorization: request.headers[.authorization])
        else { return nil }
        return (service, token)
    }

    /// Whether the request carries a token of this server (for any vault).
    private func knowsToken(_ request: Request) -> Bool {
        TokenAuthenticator(tokens: registry.all()).authenticate(authorization: request.headers[.authorization]) != nil
    }

    /// The answer to a plain HTTP request of the address (no upgrade): 404 where no agent is offered, otherwise 401
    /// without a valid token and 426 ("this is a WebSocket") with one.
    func agentRequest(_ request: Request, _ route: Route) -> Response {
        if agents.isEnabled, isRefused(route), knowsToken(request) { return Response(status: .serviceUnavailable) }
        guard agents.isEnabled, let service = route.service, !agents.configuration.agents(for: service.name).isEmpty
        else {
            // Whoever has no token learns nothing about which vaults offer an agent.
            return knowsToken(request) ? Response(status: .notFound) : unauthorized()
        }
        guard let (_, token) = authenticatedAgent(request, route) else { return unauthorized() }
        if let limited = admit(token, scope: .acp) { return limited }
        var headers = HTTPFields()
        headers[.upgrade] = "websocket"
        headers[.connection] = "Upgrade"
        return Response(status: HTTPResponse.Status(code: 426), headers: headers)
    }

    /// The check before the WebSocket of the agent is upgraded (the same checks as for the notifications: origin, the
    /// lockout of a client that sent wrong secrets, the requests per token). A refusal of the token is not an HTTP
    /// status, which the WebSocket library would turn into a redirect: the connection is accepted and closed with the
    /// code of the protocol (4401 no or a wrong token, 4403 a token that may not use this vault or agent, 4429 no place
    /// left), so the client can tell it from an outage.
    func allowAgent(_ request: Request, _ context: NotifyContext, _ route: Route) async -> RouterShouldUpgrade {
        guard agents.isEnabled, !route.malformed, request.headers[Self.acpVersionHeader] != nil else {
            return knowsToken(request) ? refuseUpgrade(.notFound, kind: .acp) : refuse(context, 4401, "unauthorized")
        }
        guard
            originAllowed(
                origin: request.headers[.origin], host: request.head.authority, allowed: configuration.allowedOrigins)
        else { return refuseUpgrade(.forbidden, kind: .acp) }
        let client = clientKey(request, context.remoteAddress)
        if await lockoutWait(request, route, .acp, client) != nil {
            metrics.rateLimited("lockout")
            return refuseUpgrade(.tooManyRequests, kind: .acp)
        }
        // An outage, which the client tries again, and not a refusal of the token, which it does not.
        if isRefused(route), knowsToken(request) {
            metrics.request(.acp, status: 503)
            return refuse(context, 1013, "the vault is not served")
        }
        guard let (service, token) = authenticatedAgent(request, route) else {
            if request.headers[.authorization] != nil { recordFailure(client, .acp) }
            let known = knowsToken(request)
            metrics.request(.acp, status: known ? 403 : 401)
            return refuse(context, known ? 4403 : 4401, known ? "no access to this vault" : "unauthorized")
        }
        if admit(token, scope: .acp) != nil { return refuseUpgrade(.tooManyRequests, kind: .acp) }
        let name = request.headers[Self.acpAgentHeader]
        guard name.map(ACPAgentConfiguration.isValidName) ?? true,
            let agent = agents.configuration.agent(named: name, vault: service.name)
        else {
            metrics.request(.acp, status: 403)
            return refuse(context, 4403, "no such agent")
        }
        // Neither side takes the other's word: the vault decides, and a client that expects something else is refused.
        let encrypted: Bool
        switch service.agentSecurity {
        case .plain: encrypted = false
        case .encrypted(let key, _):
            // A locked vault is an outage, never a plain connection.
            guard key != nil else {
                metrics.request(.acp, status: 503)
                return refuse(context, 1013, "the vault is not served")
            }
            encrypted = true
        }
        guard (request.headers[Self.acpEncryptionHeader] != nil) == encrypted else {
            metrics.request(.acp, status: 426)
            context.agent.set(.incompatible)
            return .upgrade()
        }
        guard let reservations = await agents.reserve(token.name) else {
            metrics.request(.acp, status: 429)
            return refuse(context, 4429, "too many connections")
        }
        context.agent.set(
            .session(
                ACPSessionRequest(
                    host: agents, service: service, token: token, agent: agent, listeningHost: configuration.host,
                    security: service.agentSecurity, reservations: reservations,
                    recheckInterval: agents.recheckInterval)))
        metrics.request(.acp, status: 101)
        return .upgrade()
    }

    private func refuse(_ context: NotifyContext, _ code: UInt16, _ reason: String) -> RouterShouldUpgrade {
        context.agent.set(.refuse(code: code, reason: reason))
        return .upgrade()
    }

    /// Runs the connection of a remote agent (or closes a refused one).
    func serveAgent(
        _ admission: ACPAdmission, _ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter
    ) async throws {
        switch admission {
        case .refuse(let code, let reason):
            // A workaround, not a fix: the close comes a moment after the handshake because a client library
            // (swift-websocket, which our tests use) never learns about the end of a connection that comes while it
            // still takes the upgrade response, and waits for it for ever. A client that is held up for longer still
            // runs into it. The real fix belongs to that library; the client of the app is not affected.
            try? await Task.sleep(for: .milliseconds(50))
            await closeSocket(outbound, code, reason)
        case .incompatible:
            try? await Task.sleep(for: .milliseconds(50))  // the same workaround
            try? await outbound.write(.text(ACPWire.incompatibleHello))
            // The client closes by itself; the close is for one that does not.
            try? await Task.sleep(for: .milliseconds(500))
            await closeSocket(outbound, ACPCloseCode.policy, "update Note62 and the server together")
        case .session(let request):
            try await ACPSession(request: request).run(inbound, outbound)
        }
    }
}

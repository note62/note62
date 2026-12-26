import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdWebSocket
import MCPKit

extension NoteServer {
    /// The WebSocket of the notifications (docs/13). Every other request goes to the ordinary router. A request of
    /// this address that is not allowed to become a WebSocket (no or a wrong token, a vault without WebDAV, no place
    /// left) is answered with a redirect to itself by the WebSocket library and the connection fails; the same
    /// request without the upgrade gets the usual answer of the router (401, 404, 429).
    ///
    /// A handshake with an `Origin` header (a browser) is only accepted from the host it was sent to or from a
    /// configured origin (`allowed_origins`), as for MCP. The login is a header the WebSocket API of a browser cannot
    /// send, but a browser that holds the Basic credentials of the server (the user typed them for WebDAV) adds them
    /// to a handshake started by any page, so the origin is checked as well. The app sends none.
    func webSocketRouter() -> Router<NotifyContext> {
        let router = Router(context: NotifyContext.self)
        router.ws("/**") { [self] request, context in
            await allowNotifications(request, context)
        } onUpgrade: { [self] inbound, outbound, context in
            if let admission = context.requestContext.agent.take() {
                try await serveAgent(admission, inbound, outbound)
                return
            }
            // The place reserved by the check before the upgrade.
            guard let (endpoint, reservation) = context.requestContext.reservation.take() else {
                try await outbound.close(.policyViolation, reason: "not allowed")
                return
            }
            try await endpoint.serve(inbound, outbound, reservation: reservation)
        }
        return router
    }

    /// The checks of the HTTP side apply to the handshake as well (it is the first request of the connection and
    /// does not pass the router): the lockout of a client that sent too many wrong secrets, the count of a wrong
    /// one, the requests per token and the metrics. The WebSocket library answers a refusal itself, so the status
    /// that is counted is the one the plain request would get.
    private func allowNotifications(_ request: Request, _ context: NotifyContext) async -> RouterShouldUpgrade {
        let route = route(path: request.uri.path, prefix: publicPrefix(of: request))
        if route.rest == Self.acpPath { return await allowAgent(request, context, route) }
        guard !route.malformed, route.rest == ["dav", DAVStore.reservedName, "notify"] else { return .dontUpgrade }
        guard
            originAllowed(
                origin: request.headers[.origin], host: request.head.authority, allowed: configuration.allowedOrigins)
        else { return refuseUpgrade(.forbidden) }
        let client = clientKey(request, context.remoteAddress)
        if await lockoutWait(request, route, .dav, client) != nil {
            metrics.rateLimited("lockout")
            return refuseUpgrade(.tooManyRequests)
        }
        let known = TokenAuthenticator(tokens: registry.all()).authenticate(
            authorization: request.headers[.authorization], allowBasic: true)
        if isRefused(route), known != nil { return refuseUpgrade(.serviceUnavailable) }
        guard let (service, token) = authenticated(request, route, basic: true) else {
            if request.headers[.authorization] != nil { recordFailure(client, .dav) }
            return refuseUpgrade(.unauthorized)
        }
        if admit(token, scope: .dav) != nil { return refuseUpgrade(.tooManyRequests) }
        guard let notify = service.notify, let reservation = await notify.limiter.reserve(token.name) else {
            return refuseUpgrade(.notFound)
        }
        context.reservation.set(notify, reservation)
        metrics.request(.dav, status: 101)
        return .upgrade()
    }

    func refuseUpgrade(_ status: HTTPResponse.Status, kind: EndpointKind = .dav) -> RouterShouldUpgrade {
        metrics.request(kind, status: Int(status.code))
        return .dontUpgrade
    }
}

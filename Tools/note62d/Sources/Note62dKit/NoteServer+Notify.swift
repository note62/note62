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
        } onUpgrade: { inbound, outbound, context in
            // The place reserved by the check before the upgrade.
            guard let (endpoint, reservation) = context.requestContext.reservation.take() else {
                try await outbound.close(.policyViolation, reason: "not allowed")
                return
            }
            try await endpoint.serve(inbound, outbound, reservation: reservation)
        }
        return router
    }

    private func allowNotifications(_ request: Request, _ context: NotifyContext) async -> RouterShouldUpgrade {
        let route = route(path: request.uri.path, prefix: publicPrefix(of: request))
        guard !route.malformed, route.rest == ["dav", DAVStore.reservedName, "notify"],
            originAllowed(
                origin: request.headers[.origin], host: request.head.authority, allowed: configuration.allowedOrigins),
            let (service, token) = authenticated(request, route, basic: true), let notify = service.notify,
            let reservation = await notify.limiter.reserve(token.name)
        else { return .dontUpgrade }
        context.reservation.set(notify, reservation)
        return .upgrade()
    }
}

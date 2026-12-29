import Foundation
import HTTPTypes
import Hummingbird
import IndexKit
import MCPKit
import NIOCore
import TasksKit

/// The operations side of the server (docs/13): the limits of requests and of failed logins, the calendar feeds with
/// their authentication and the metrics.
extension NoteServer {
    // MARK: Limits

    /// The client the limits count: the address of the connection, or behind a trusted reverse proxy the one it
    /// forwarded. A header from a sender that is not a trusted proxy is ignored (and reported once): the connection
    /// is the client, so the header cannot be used to dodge the lockout.
    func clientKey(_ request: Request, _ address: SocketAddress?) -> String {
        let peer = peerAddress(request, address)
        let forwarded = request.headers[values: .xForwardedFor]
        if !forwarded.isEmpty, !clientAddress.isTrustedProxy(peer: peer), forwardedWarning.first() {
            log(
                "a request carries X-Forwarded-For from a sender that is not in [rate_limit] trusted_proxies: the "
                    + "header is ignored and the address of the connection counts as the client; behind a reverse "
                    + "proxy, name it in trusted_proxies")
        }
        return clientAddress.resolve(peer: peer, forwardedFor: forwarded)
    }

    /// Whether the request carries a secret at all: an `Authorization` header, or for a calendar feed a secret in the
    /// address (the segment is not the name of a feed that asks for a password).
    func carriesSecret(_ request: Request, _ route: Route, _ kind: EndpointKind) async -> Bool {
        switch kind {
        case .other: return false
        case .upload: return route.rest.count == 2 || request.headers[.authorization] != nil
        case .ical:
            if request.headers[.authorization] != nil { return true }
            guard let service = route.service, route.rest.count == 3 else { return true }
            return await service.calendar.basicFeed(named: route.rest[1]) == nil
        default: return request.headers[.authorization] != nil
        }
    }

    /// Whether the request carries a secret that is valid for what it asks for (to let it through a lockout).
    func secretIsValid(_ request: Request, _ route: Route, _ kind: EndpointKind) async -> Bool {
        switch kind {
        case .mcp: return toolSession(request, route) != nil || authenticated(request, route, basic: false) != nil
        case .dav: return authenticated(request, route, basic: true) != nil
        case .acp: return authenticatedAgent(request, route) != nil
        case .upload:
            guard let service = route.service else { return false }
            guard route.rest.count == 2 else { return uploadKey(request, service) != nil }
            return await uploads.isOpen(route.rest[1], vault: service.name)
        case .metrics, .healthz: return monitoringAuthorized(request)
        case .ical:
            guard let service = route.service, route.rest.count == 3 else { return false }
            if await service.calendar.feed(forSecret: route.rest[1]) != nil { return true }
            guard let named = await service.calendar.basicFeed(named: route.rest[1]) else { return false }
            guard let presented = TokenAuthenticator.secret(in: request.headers[.authorization], allowBasic: true)
            else { return false }
            return named.matches(presented)
        case .other: return false
        }
    }

    /// The seconds a request is refused for by the lockout of its client, or nil. Only a request that carries a
    /// secret that is not valid is refused; one without a secret goes on to be asked for one.
    func lockoutWait(_ request: Request, _ route: Route, _ kind: EndpointKind, _ client: String) async -> Int? {
        guard let wait = lockedOut(client, kind), await carriesSecret(request, route, kind) else { return nil }
        return await secretIsValid(request, route, kind) ? nil : wait
    }

    func lockedOut(_ client: String, _ kind: EndpointKind) -> Int? {
        if kind == .healthz && configuration.monitoring.healthzPublic { return nil }
        return limiter.lockedOut(client)
    }

    func recordFailure(_ client: String, _ kind: EndpointKind) {
        metrics.authFailure(kind)
        if limiter.recordFailure(client) {
            metrics.lockedOut()
            log("a client sent too many wrong secrets and is refused for \(configuration.rateLimit.lockoutSeconds) s")
        }
    }

    /// Nil while the token is within its limit, else the answer `429`. A token has a bucket of its own for each scope.
    func admit(_ token: AccessToken, scope: AccessToken.Scope) -> Response? {
        let limits = configuration.rateLimit
        let perMinute = scope == .dav ? limits.davRequestsPerMinute : limits.requestsPerMinute
        return admit(key: "\(scope.rawValue):\(token.name)", perMinute: perMinute)
    }

    func admit(key: String, perMinute: Int) -> Response? {
        guard let wait = limiter.take(key, perMinute: perMinute) else { return nil }
        metrics.rateLimited("token")
        return tooManyRequests(wait)
    }

    func tooManyRequests(_ seconds: Int) -> Response {
        var response = json(.tooManyRequests, ["error": "too many requests"])
        response.headers[.retryAfter] = String(max(1, seconds))
        return response
    }

    func feed(
        _ request: Request, _ route: Route, secret: String, file: String, client: String
    ) async throws -> Response {
        // An unknown vault, feed or token is a 404, so the URL does not say whether a feed exists.
        let variant: ICalVariant
        switch file {
        case "tasks.ics": variant = .event
        case "tasks-vtodo.ics": variant = .todo
        default: return Response(status: .notFound)
        }
        guard let service = route.service else {
            recordFailure(client, .ical)
            return Response(status: .notFound)
        }
        let feed: CalendarFeed
        if let found = await service.calendar.feed(forSecret: secret) {
            feed = found
        } else if let named = await service.calendar.basicFeed(named: secret) {
            // The feed asks for a password (Basic, or Bearer) and has no secret in its address.
            let header = request.headers[.authorization]
            guard let presented = TokenAuthenticator.secret(in: header, allowBasic: true), named.matches(presented)
            else {
                if header != nil { recordFailure(client, .ical) }
                var response = json(.unauthorized, ["error": "unauthorized"])
                response.headers[.wwwAuthenticate] = "Basic realm=\"note62d\", charset=\"UTF-8\""
                return response
            }
            feed = named
        } else {
            recordFailure(client, .ical)
            return Response(status: .notFound)
        }
        if let limited = admit(key: "feed:\(feed.name)", perMinute: configuration.rateLimit.feedRequestsPerMinute) {
            return limited
        }
        guard case .ready = await service.state.phase else { return notReady() }
        let rendered = try await service.calendar.render(feed, variant: variant)
        var headers = HTTPFields()
        headers[.eTag] = rendered.etag
        headers[.lastModified] = CalendarEndpoint.httpDate(rendered.modified)
        headers[.cacheControl] = "private, max-age=60"
        if feed.basicAuth { headers[.vary] = "Authorization" }
        let condition = request.headers[.ifNoneMatch] ?? ""
        if CalendarEndpoint.matches(ifNoneMatch: condition, etag: rendered.etag) {
            return Response(status: .notModified, headers: headers)
        }
        headers[.contentType] = "text/calendar; charset=utf-8"
        return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(bytes: rendered.data)))
    }

    // MARK: Metrics

    func monitoringAuthorized(_ request: Request) -> Bool {
        guard let stored = configuration.monitoring.token,
            let presented = TokenAuthenticator.secret(in: request.headers[.authorization])
        else { return false }
        return SecretDigest.matches(stored: stored, presented: presented)
    }

    func monitoringUnauthorized() -> Response {
        var response = json(.unauthorized, ["error": "unauthorized"])
        response.headers[.wwwAuthenticate] = "Bearer realm=\"note62d\""
        return response
    }

    /// `GET /metrics`: Prometheus text. Off (404) unless `[monitoring] metrics` is on; then it needs the monitoring
    /// token, which opens nothing else. The text has counts and times, never a name, a path or a secret.
    func metricsRequest(_ request: Request) async -> Response {
        guard configuration.monitoring.metrics else { return Response(status: .notFound) }
        guard request.method == .get else { return Response(status: .methodNotAllowed, headers: [.allow: "GET"]) }
        guard monitoringAuthorized(request) else { return monitoringUnauthorized() }
        if let limited = admit(key: "metrics", perMinute: configuration.rateLimit.requestsPerMinute) { return limited }
        var reports = refusedVaults.map {
            ServerMetrics.VaultReport(
                name: $0, ready: false, failed: true, notes: nil, tasks: nil, index: VaultMetrics().snapshot)
        }
        for service in services {
            let phase = await service.state.phase
            var failed = false
            if case .failed = phase { failed = true }
            let stats = try? await service.index.stats()
            reports.append(
                ServerMetrics.VaultReport(
                    name: service.name, ready: phase == .ready, failed: failed, notes: stats?.notes,
                    tasks: stats?.tasks, index: service.metrics.snapshot))
        }
        let text = metrics.render(vaults: reports, tracked: limiter.tracked, version: Self.version)
        return Response(
            status: .ok,
            headers: [.contentType: "text/plain; version=0.0.4; charset=utf-8", .cacheControl: "no-store"],
            body: .init(byteBuffer: ByteBuffer(string: text)))
    }
}

import Foundation
import HTTPTypes
import Hummingbird
import IndexKit
import MCPKit
import TasksKit
import VaultKit

/// The headless server (docs/13): the vaults, their indexes and the HTTP endpoints over them.
///
/// Every vault has its own addresses, `/v/<name>/…`; the vault of the `[vault]` section (the single-vault
/// configuration) is served without the prefix as well:
///
/// - `POST /mcp` – MCP over Streamable HTTP, bearer token (``MCPEndpoint``),
/// - `GET /ical/<token>/tasks.ics` and `tasks-vtodo.ics` – the iCal feeds (``CalendarEndpoint``),
/// - `/dav/…` – the WebDAV sync server and its extensions (``DAVEndpoint``),
/// - `GET /healthz` – is the server up and has it indexed its vaults (not per vault).
///
/// A token opens only the vaults it names, so a secret of one vault is a wrong secret in another. ``init(configuration:extraTools:log:)``
/// opens the vaults and their indexes, ``router()`` makes the routes (the tests use it without a socket), ``run()``
/// serves until the process is stopped and keeps the indexes up to date.
public final class NoteServer: Sendable {
    public static let version = "0.1.0"

    public let configuration: ServerConfiguration
    let services: [VaultService]
    private let servicesByName: [String: VaultService]
    private let defaultService: VaultService?
    private let log: @Sendable (String) -> Void

    typealias Context = BasicRequestContext

    static let sessionHeader = HTTPField.Name("Mcp-Session-Id")!
    static let maxBodyBytes = 1_048_576 + 4096

    /// The first vault (for the single-vault tests and tools).
    public var vault: Vault { services[0].vault }
    public var index: VaultIndex { services[0].index }
    public var state: ServerState { services[0].state }

    /// - Parameter extraTools: tools added to the read-only note tools of every vault; a tool that is not read-only
    ///   is offered only to tokens with the write permission (the tests use this, the write tools come later).
    public init(
        configuration: ServerConfiguration, extraTools: [MCPTool] = [],
        log: @escaping @Sendable (String) -> Void = { message in
            FileHandle.standardError.write(Data(("note62d: " + message + "\n").utf8))
        }
    ) throws {
        self.configuration = configuration
        self.log = log
        let services = try configuration.vaults.map {
            try VaultService(configuration: $0, server: configuration, extraTools: extraTools, log: log)
        }
        self.services = services
        servicesByName = Dictionary(uniqueKeysWithValues: services.map { ($0.name, $0) })
        defaultService = configuration.defaultVault.flatMap { name in services.first { $0.name == name } }
    }

    // MARK: Running

    /// Serves until the process gets SIGINT or SIGTERM. The vaults are indexed in the background.
    public func run() async throws {
        let application = makeApplication()
        log(
            "listening on \(configuration.host):\(configuration.port), vaults: "
                + services.map(\.name).joined(separator: ", "))
        let indexing = Task { await indexAndWatch() }
        defer { indexing.cancel() }
        try await application.runService()
    }

    /// The HTTP application over ``router()``, listening where the configuration says.
    public func makeApplication() -> some ApplicationProtocol {
        Application(
            router: router(),
            configuration: .init(
                address: .hostname(configuration.host, port: configuration.port), serverName: "note62d"))
    }

    /// Indexes every vault, then follows their changes until the task is cancelled. A vault that fails is marked
    /// failed and the others go on.
    public func indexAndWatch() async {
        await withTaskGroup(of: Void.self) { group in
            for service in services { group.addTask { await service.indexAndWatch() } }
        }
    }

    /// Indexes the vaults once and marks the server ready, without a watcher (for the tests).
    public func synchronize() async throws {
        for service in services { try await service.synchronize() }
    }

    // MARK: Routes

    /// Where a request path leads: the vault (nil for a name nobody has), the rest of the path inside it and the
    /// address of the vault as the client sees it (public prefix included), for the addresses in answers.
    struct Route {
        var service: VaultService?
        var rest: [String]
        var base: String
    }

    /// The prefixes a reverse proxy may have put in front: the one it announced and the configured one.
    private func publicPrefix(of request: Request) -> [String] {
        var announced: [String] = []
        if configuration.trustForwardedHeaders, let value = request.headers[.xForwardedPrefix] {
            announced = Self.segments(of: value)
        }
        return announced.isEmpty ? Self.segments(of: configuration.publicPath) : announced
    }

    /// Plain segments of a prefix, or none when anything in it could change the address (`..`, spaces).
    static func segments(of path: String) -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.allSatisfy({ $0 != "." && $0 != ".." && !$0.contains(where: \.isWhitespace) }) else { return [] }
        return parts
    }

    func route(path: String, prefix: [String]) -> Route {
        var parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let decoded = parts.map { $0.removingPercentEncoding ?? $0 }
        // A proxy that does not strip its prefix leaves it in the path; one that does leaves nothing to strip.
        var stripped = 0
        if !prefix.isEmpty, decoded.starts(with: prefix) {
            stripped = prefix.count
            parts.removeFirst(stripped)
        }
        let segments = Array(decoded.dropFirst(stripped))
        let publicBase = prefix.isEmpty ? "" : "/" + prefix.joined(separator: "/")
        if segments.count >= 2, segments[0] == "v" {
            return Route(
                service: servicesByName[segments[1]], rest: Array(segments.dropFirst(2)),
                base: publicBase + "/v/" + DAVEndpoint.encode(segments[1]))
        }
        return Route(service: defaultService, rest: segments, base: publicBase)
    }

    public func router() -> Router<BasicRequestContext> {
        let router = Router<BasicRequestContext>()
        router.add(middleware: Dispatch(server: self))
        return router
    }

    private struct Dispatch: RouterMiddleware {
        let server: NoteServer

        func handle(
            _ request: Request, context: BasicRequestContext,
            next: (Request, BasicRequestContext) async throws -> Response
        ) async throws -> Response {
            try await server.dispatch(request)
        }
    }

    private func dispatch(_ request: Request) async throws -> Response {
        let prefix = publicPrefix(of: request)
        let route = route(path: request.uri.path, prefix: prefix)
        let rest = route.rest
        let method = request.method
        if route.base.isEmpty, rest == ["healthz"], method == .get {
            return await health(request)
        }
        switch rest.first {
        case "mcp" where rest.count == 1:
            return try await mcpRequest(request, route)
        case "dav":
            return await davRequest(request, route, prefix: prefix)
        case "ical" where rest.count == 3 && method == .get:
            return try await feed(request, route, secret: rest[1], file: rest[2])
        default:
            return Response(status: .notFound)
        }
    }

    // MARK: Authentication

    /// The service for an authenticated endpoint, or the answer. A request without a valid token for the vault gets
    /// 401 whether the vault exists or not; one with a token that opens some other vault learns the vault is
    /// not there (404). So the existence of a vault is told only to someone who has a token for some vault.
    private func authenticated(
        _ request: Request, _ route: Route, basic: Bool
    ) -> (VaultService, AccessToken)? {
        guard let service = route.service,
            let token = service.authenticator.authenticate(
                authorization: request.headers[.authorization], allowBasic: basic)
        else { return nil }
        return (service, token)
    }

    private func refusal(_ request: Request, _ route: Route, basic: Bool) -> Response {
        let known = TokenAuthenticator(tokens: configuration.tokens).authenticate(
            authorization: request.headers[.authorization], allowBasic: basic)
        if route.service == nil, known != nil { return Response(status: .notFound) }
        return basic ? DAVEndpoint.unauthorized() : unauthorized()
    }

    // MARK: Endpoints

    private func health(_ request: Request) async -> Response {
        var phases: [(String, ServerState.Phase)] = []
        for service in services { phases.append((service.name, await service.state.phase)) }
        let status: String
        if phases.contains(where: { if case .failed = $0.1 { true } else { false } }) {
            status = "error"
        } else if phases.contains(where: { $0.1 == .starting }) {
            status = "starting"
        } else {
            status = "ok"
        }
        var body: [String: JSONValue] = ["status": .string(status), "version": .string(Self.version)]
        // The names of the vaults are told to someone with a token, and only the vaults the token opens.
        let token = TokenAuthenticator(tokens: configuration.tokens).authenticate(
            authorization: request.headers[.authorization], allowBasic: true)
        if let token {
            var vaults: [String: JSONValue] = [:]
            for (name, phase) in phases where token.opens(name) {
                switch phase {
                case .ready: vaults[name] = "ok"
                case .starting: vaults[name] = "starting"
                case .failed: vaults[name] = "error"
                }
            }
            body["vaults"] = .object(vaults)
        }
        // The reason of a failure is in the log; the endpoint has no login, so it says nothing about the vaults.
        return json(status == "ok" ? .ok : .serviceUnavailable, .object(body))
    }

    private func mcpRequest(_ request: Request, _ route: Route) async throws -> Response {
        switch request.method {
        case .post:
            guard
                originAllowed(
                    origin: request.headers[.origin], host: request.head.authority,
                    allowed: configuration.allowedOrigins)
            else { return json(.forbidden, ["error": "origin not allowed"]) }
            guard let (service, token) = authenticated(request, route, basic: false) else {
                return refusal(request, route, basic: false)
            }
            guard case .ready = await service.state.phase else { return notReady() }
            let buffer = try await request.body.collect(upTo: Self.maxBodyBytes)
            let reply = await service.mcp.post(
                body: Data(buffer.readableBytesView), token: token, sessionID: request.headers[Self.sessionHeader])
            var headers = HTTPFields()
            if let id = reply.sessionID { headers[Self.sessionHeader] = id }
            guard let body = reply.body else {
                return Response(status: HTTPResponse.Status(code: reply.status), headers: headers)
            }
            headers[.contentType] = "application/json"
            return Response(
                status: HTTPResponse.Status(code: reply.status), headers: headers,
                body: .init(byteBuffer: ByteBuffer(bytes: body)))
        case .get:
            // The server never opens a stream of its own (the transport allows that).
            guard authenticated(request, route, basic: false) != nil else {
                return refusal(request, route, basic: false)
            }
            return Response(status: .methodNotAllowed, headers: [.allow: "POST, DELETE"])
        case .delete:
            guard let (service, token) = authenticated(request, route, basic: false) else {
                return refusal(request, route, basic: false)
            }
            guard let id = request.headers[Self.sessionHeader], await service.mcp.close(sessionID: id, token: token)
            else { return Response(status: .notFound) }
            return Response(status: .noContent)
        default:
            return Response(status: .notFound)
        }
    }

    private func davRequest(_ request: Request, _ route: Route, prefix: [String]) async -> Response {
        guard let (service, token) = authenticated(request, route, basic: true) else {
            return refusal(request, route, basic: true)
        }
        guard let dav = service.dav else { return Response(status: .notFound) }
        let base = route.base + "/dav"
        // The destination of a MOVE must lie in the same vault.
        let owner = service
        let resolve: @Sendable (String) -> String? = { [self] path in
            let target = self.route(path: path, prefix: prefix)
            guard target.service === owner, target.rest.first == "dav" else { return nil }
            return target.rest.dropFirst().joined(separator: "/")
        }
        return await dav.handle(
            request, token: token, path: route.rest.dropFirst().joined(separator: "/"), base: base,
            resolveDestination: resolve)
    }

    private func feed(_ request: Request, _ route: Route, secret: String, file: String) async throws -> Response {
        // An unknown vault, feed or token is a 404, so the URL does not say whether a feed exists.
        let variant: ICalVariant
        switch file {
        case "tasks.ics": variant = .event
        case "tasks-vtodo.ics": variant = .todo
        default: return Response(status: .notFound)
        }
        guard let service = route.service, let feed = await service.calendar.feed(forSecret: secret)
        else { return Response(status: .notFound) }
        guard case .ready = await service.state.phase else { return notReady() }
        let rendered = try await service.calendar.render(feed, variant: variant)
        var headers = HTTPFields()
        headers[.eTag] = rendered.etag
        headers[.lastModified] = CalendarEndpoint.httpDate(rendered.modified)
        headers[.cacheControl] = "private, max-age=60"
        let condition = request.headers[.ifNoneMatch] ?? ""
        if CalendarEndpoint.matches(ifNoneMatch: condition, etag: rendered.etag) {
            return Response(status: .notModified, headers: headers)
        }
        headers[.contentType] = "text/calendar; charset=utf-8"
        return Response(status: .ok, headers: headers, body: .init(byteBuffer: ByteBuffer(bytes: rendered.data)))
    }

    private func unauthorized() -> Response {
        var response = json(.unauthorized, ["error": "unauthorized"])
        response.headers[.wwwAuthenticate] = "Bearer realm=\"note62d\""
        return response
    }

    private func notReady() -> Response {
        var response = json(.serviceUnavailable, ["error": "the vault is being indexed"])
        response.headers[.retryAfter] = "5"
        return response
    }

    private func json(_ status: HTTPResponse.Status, _ value: JSONValue) -> Response {
        Response(
            status: status, headers: [.contentType: "application/json"],
            body: .init(byteBuffer: ByteBuffer(bytes: value.serialized())))
    }
}

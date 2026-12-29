import Foundation
import HTTPTypes
import Hummingbird
import IndexKit
import MCPKit
import NIOCore
import SyncKit
import TasksKit
import VaultKit

/// The headless server (docs/13): the vaults, their indexes and the HTTP endpoints over them.
///
/// Every vault has its own addresses, `/v/<name>/…`; the vault of the `[vault]` section (the single-vault
/// configuration) is served without the prefix as well:
///
/// - `POST /mcp` – MCP over Streamable HTTP, bearer token (``MCPEndpoint``),
/// - `GET /ical/<token>/tasks.ics` and `tasks-vtodo.ics` – the iCal feeds (``CalendarEndpoint``),
/// - `PUT /upload/<key>` – one file sent with a one-time link of the MCP tool `request_upload`,
/// - `PUT /upload?name=…` – a file added by a service with its upload key,
/// - `/dav/…` – the WebDAV sync server and its extensions (``DAVEndpoint``),
/// - `GET /healthz` – is the server up and has it indexed its vaults (not per vault),
/// - `GET /metrics` – Prometheus metrics of the instance, off by default and protected by a token of its own.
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
    /// The names of the configured vaults that are not served (their ignore rules are not known).
    let refusedVaults: [String]
    let log: @Sendable (String) -> Void
    /// The tokens of the configuration and of the token store.
    let registry: TokenRegistry
    let limiter: RateLimiter
    /// The open upload links of every vault.
    let uploads: UploadLinks
    let metrics = ServerMetrics()
    let clientAddress: ClientAddress
    let peerAddress: @Sendable (Request, SocketAddress?) -> String?
    let forwardedWarning = Once()
    /// The remote ACP agents (docs/13); nothing happens in it unless the configuration has agents.
    let agents: ACPHost

    typealias Context = ServerRequestContext

    static let sessionHeader = HTTPField.Name("Mcp-Session-Id")!
    static let maxBodyBytes = 1_048_576 + 4096

    /// The first vault (for the single-vault tests and tools).
    public var vault: Vault { services[0].vault }
    public var index: VaultIndex { services[0].index }
    public var state: ServerState { services[0].state }

    /// - Parameter extraTools: tools added to the read-only note tools of every vault; a tool that is not read-only
    ///   is offered only to tokens with the write permission (the tests use this, the write tools come later).
    public convenience init(
        configuration: ServerConfiguration, extraTools: [MCPTool] = [],
        log: @escaping @Sendable (String) -> Void = { message in
            FileHandle.standardError.write(Data(("note62d: " + message + "\n").utf8))
        }
    ) throws {
        try self.init(configuration: configuration, extraTools: extraTools, log: log, hooks: Hooks())
    }

    /// What the tests replace: where a request comes from (the test client has no socket), how often the token store
    /// is looked at, and the watch limit of the user.
    struct Hooks {
        var peerAddress: (@Sendable (Request, SocketAddress?) -> String?)?
        var registryInterval: TimeInterval = 1
        var inotifyLimit: Int? = WatchLimit.inotifyLimit()
        var environment: [String: String] = ProcessInfo.processInfo.environment
        var acpRecheck: Duration = .seconds(5)
        var acpObserveResources: (@Sendable (AnyObject) -> Void)?
        /// The key derivation a header may have when a client replaces it (the tests use a cheap one).
        var encryptionPolicy: VaultEncryptionPolicy = .standard
        /// The time the upload links expire by.
        var uploadClock: @Sendable () -> Date = { Date() }
    }

    init(
        configuration: ServerConfiguration, extraTools: [MCPTool] = [], log: @escaping @Sendable (String) -> Void,
        hooks: Hooks
    ) throws {
        self.configuration = configuration
        self.log = log
        let registry = try TokenRegistry(configuration: configuration, interval: hooks.registryInterval, log: log)
        self.registry = registry
        let limiter = RateLimiter(configuration: configuration.rateLimit)
        self.limiter = limiter
        let uploads = UploadLinks(limits: configuration.uploads, clock: hooks.uploadClock)
        self.uploads = uploads
        clientAddress = ClientAddress(trustedProxies: configuration.rateLimit.trustedProxies)
        peerAddress = hooks.peerAddress ?? { _, address in address?.ipAddress }
        // The vaults are checked against one another before anything is created or opened: two vaults that would
        // share a folder or an index must stop the start, and a refused start leaves nothing on the disk. The first
        // check needs no vault id (the folders and the indexes the configuration names); the default index folder
        // depends on the id, so it is checked once the vaults are open.
        try Self.checkFeedVaults(configuration)
        for entry in configuration.vaults {
            let manifest = URL(fileURLWithPath: entry.path, isDirectory: true).appendingPathComponent(
                ".note62/vault.json")
            if !configuration.allowInit && !entry.allowInit && !FileManager.default.fileExists(atPath: manifest.path) {
                let place = entry.name == ServerConfiguration.defaultVaultName ? "[vault]" : "its [[vaults]] entry"
                throw ConfigurationError(
                    "\(entry.path) is not a Note62 vault (no .note62/vault.json). "
                        + "Open it in Note62 first or set allow_init = true in \(place).")
            }
        }
        let (opened, refused) = try Self.openVaults(configuration)
        for vault in refused { log("vault '\(vault.name)' is not served: \(vault.reason)") }
        guard !opened.isEmpty else {
            throw ConfigurationError(refused.map { "Vault '\($0.name)': \($0.reason)." }.joined(separator: " "))
        }
        refusedVaults = refused.map(\.name)
        let services = try opened.map {
            try VaultService(
                configuration: $0.configuration, vault: $0.vault, indexDirectory: $0.index, stateDirectory: $0.state,
                server: configuration, registry: registry, uploads: uploads, limiter: limiter,
                extraTools: extraTools,
                inotifyLimit: hooks.inotifyLimit, encryptionPolicy: hooks.encryptionPolicy, log: log)
        }
        self.services = services
        var host = try ACPHost(
            configuration: configuration.acp, vaultRoots: services.map { $0.vault.rootURL } + refused.map(\.root),
            environment: hooks.environment, log: log)
        host.recheckInterval = hooks.acpRecheck
        host.resourcesObserver = hooks.acpObserveResources
        agents = host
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
        do {
            try await application.runService()
        } catch {
            await stopAgents()
            throw error
        }
        await stopAgents()
    }

    /// The server stops: every agent is ended and the changes they made are applied before the process goes on.
    func stopAgents() async {
        await agents.terminateAll()
        await agents.drain()
    }

    /// The HTTP application over ``router()``, listening where the configuration says. The notifications of changes
    /// (`.note62d/notify`) are WebSockets, upgraded by ``webSocketRouter()`` before the request reaches the router.
    public func makeApplication() -> some ApplicationProtocol {
        Application(
            router: router(),
            server: .http1WebSocketUpgrade(
                webSocketRouter: webSocketRouter(),
                // A message of the remote agent is one frame, up to the largest message of the protocol.
                configuration: .init(ws: .init(maxFrameSize: ACPConfiguration.maxMessageBytes + 4096))),
            configuration: .init(
                address: .hostname(configuration.host, port: configuration.port), serverName: "note62d"),
            onServerRunning: { [agents] channel in agents.listeningPort = channel.localAddress?.port })
    }

    /// Indexes every vault, then follows their changes until the task is cancelled. A vault that fails is marked
    /// failed and the others go on.
    public func indexAndWatch() async {
        // The limit of file watches is the user's, shared by every vault: they are counted together.
        let counts = services.compactMap { $0.folderCount() }
        let total = counts.isEmpty ? nil : counts.reduce(0, +)
        await withTaskGroup(of: Void.self) { group in
            for service in services { group.addTask { await service.indexAndWatch(totalFolders: total) } }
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
        /// The address named the vault (`/v/<name>/…`), not the default one.
        var named: Bool
        /// A segment held an encoded `/` or NUL: no path of ours looks like that.
        var malformed: Bool
    }

    /// The prefix a reverse proxy announced (`X-Forwarded-Prefix`, only when the configuration trusts it) and the
    /// configured one (`public_path`, the prefix the proxy leaves in the path).
    func publicPrefix(of request: Request) -> (announced: [String], configured: [String]) {
        var announced: [String] = []
        if configuration.trustForwardedHeaders, let value = request.headers[.xForwardedPrefix] {
            announced = Self.segments(of: value)
        }
        return (announced, Self.segments(of: configuration.publicPath))
    }

    /// Plain segments of a prefix, or none when anything in it could change the address (`..`, `?`, `#`, `%` ...).
    static func segments(of path: String) -> [String] {
        ServerConfiguration.plainSegments(of: path) ?? []
    }

    /// - Parameters:
    ///   - path: the path of the request as it came, percent-encoded. It is decoded here, once.
    ///   - prefix: what the proxy announced and what it is configured to leave in the path. Addresses in answers get a
    ///     prefix only when the client used one: the announced one (the proxy stripped it), or the one found in the path.
    func route(path: String, prefix: (announced: [String], configured: [String])) -> Route {
        let raw = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let decoded = raw.map { $0.removingPercentEncoding ?? $0 }
        var segments = decoded
        var shown: [String] = []
        // The proxy that does not strip its prefix leaves it in the path; one that does announces it (or nothing).
        for candidate in [prefix.announced, prefix.configured] where !candidate.isEmpty {
            if decoded.starts(with: candidate) {
                segments = Array(decoded.dropFirst(candidate.count))
                shown = candidate
                break
            }
        }
        if shown.isEmpty { shown = prefix.announced }
        let publicBase = shown.isEmpty ? "" : "/" + shown.joined(separator: "/")
        let malformed = decoded.contains { $0.contains("/") || $0.contains("\0") }
        if segments.count >= 2, segments[0] == "v" {
            return Route(
                service: servicesByName[segments[1]], rest: Array(segments.dropFirst(2)),
                base: publicBase + "/v/" + DAVEndpoint.encode(segments[1]), named: true, malformed: malformed)
        }
        return Route(service: defaultService, rest: segments, base: publicBase, named: false, malformed: malformed)
    }

    public func router() -> Router<ServerRequestContext> {
        let router = Router(context: ServerRequestContext.self)
        router.add(middleware: Dispatch(server: self))
        return router
    }

    private struct Dispatch: RouterMiddleware {
        let server: NoteServer

        func handle(
            _ request: Request, context: ServerRequestContext,
            next: (Request, ServerRequestContext) async throws -> Response
        ) async throws -> Response {
            try await server.dispatch(request, context: context)
        }
    }

    private func dispatch(_ request: Request, context: Context) async throws -> Response {
        let prefix = publicPrefix(of: request)
        let route = route(path: request.uri.path, prefix: prefix)
        let kind = endpoint(of: route)
        let client = clientKey(request, context.remoteAddress)
        var response: Response
        // A locked-out client is refused when its request carries a secret that is not valid: nobody can try secrets,
        // and a client that shares the address with an attacker (behind a proxy) is not shut out. A request without
        // any secret goes on and gets the usual 401 with its challenge, so a client that has to be asked for a
        // password (a calendar with Basic, a WebDAV client) can still be; it is neither judged nor counted.
        if let wait = await lockoutWait(request, route, kind, client) {
            metrics.rateLimited("lockout")
            response = tooManyRequests(wait)
        } else {
            do {
                response = try await handle(request, route: route, prefix: prefix, kind: kind, client: client)
            } catch let error as HTTPResponseError {
                metrics.request(kind, status: Int(error.status.code))
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The log gets the address without the secret of a calendar feed.
                log(
                    "\(request.method) \(LogPath.redacted(request.uri.path, route: route, kind: kind)) failed: \(error)"
                )
                response = json(.internalServerError, ["error": "internal error"])
            }
            // A secret was sent and it was wrong. A request without any secret is only the first step of a client
            // that has to be asked for one, not a failure (the calendar feeds count their own misses).
            if response.status == .unauthorized, kind != .ical, request.headers[.authorization] != nil {
                recordFailure(client, kind)
            }
        }
        metrics.request(kind, status: Int(response.status.code))
        return response
    }

    private func endpoint(of route: Route) -> EndpointKind {
        let rest = route.rest
        if !route.named, rest == ["healthz"] { return .healthz }
        if !route.named, rest == ["metrics"] { return .metrics }
        switch rest.first {
        case "mcp" where rest.count == 1: return .mcp
        case "dav": return .dav
        case DAVStore.reservedName where rest == Self.acpPath: return .acp
        case "ical" where rest.count == 3: return .ical
        case "upload" where rest.count <= 2: return .upload
        default: return .other
        }
    }

    private func handle(
        _ request: Request, route: Route, prefix: (announced: [String], configured: [String]), kind: EndpointKind,
        client: String
    ) async throws -> Response {
        let method = request.method
        switch kind {
        case .healthz where method == .get:
            return await health(request)
        case .metrics:
            return await metricsRequest(request)
        default: break
        }
        if route.malformed { return Response(status: .badRequest) }
        switch kind {
        case .mcp:
            return try await mcpRequest(request, route)
        case .dav:
            return await davRequest(request, route, prefix: prefix)
        case .acp:
            return agentRequest(request, route)
        case .upload:
            return await uploadRequest(request, route, client: client)
        case .ical where method == .get:
            return try await feed(request, route, secret: route.rest[1], file: route.rest[2], client: client)
        default:
            return Response(status: .notFound)
        }
    }

    // MARK: Authentication

    /// The service for an authenticated endpoint, or the answer. A request without a valid token for the vault gets
    /// 401 whether the vault exists or not; one with a token that opens some other vault learns the vault is
    /// not there (404). So the existence of a vault is told only to someone who has a token for some vault.
    func authenticated(
        _ request: Request, _ route: Route, basic: Bool
    ) -> (VaultService, AccessToken)? {
        guard let service = route.service,
            let token = (basic ? service.davAuthenticator : service.mcpAuthenticator).authenticate(
                authorization: request.headers[.authorization], allowBasic: basic)
        else { return nil }
        return (service, token)
    }

    private func refusal(_ request: Request, _ route: Route, basic: Bool) -> Response {
        let known = TokenAuthenticator(tokens: registry.all()).authenticate(
            authorization: request.headers[.authorization], allowBasic: basic)
        if route.service == nil, known != nil {
            // Not "not found": a client must not take a vault that is not served for one that is gone.
            if isRefused(route) {
                return json(.serviceUnavailable, ["error": "the vault is not served, see the log of the server"])
            }
            return Response(status: .notFound)
        }
        return basic ? DAVEndpoint.unauthorized() : unauthorized()
    }

    /// Whether the address leads to a configured vault that is not served.
    func isRefused(_ route: Route) -> Bool {
        guard route.service == nil else { return false }
        let last = route.base.split(separator: "/").last.map { String($0).removingPercentEncoding ?? "" }
        guard let name = route.named ? last : configuration.defaultVault else { return false }
        return refusedVaults.contains(name)
    }

    // MARK: Endpoints

    private func health(_ request: Request) async -> Response {
        if !configuration.monitoring.healthzPublic, !monitoringAuthorized(request) {
            return monitoringUnauthorized()
        }
        var phases: [(String, ServerState.Phase)] = []
        for service in services { phases.append((service.name, await service.state.phase)) }
        for name in refusedVaults { phases.append((name, .failed("not served"))) }
        let status: String
        if phases.contains(where: { if case .failed = $0.1 { true } else { false } }) {
            status = "error"
        } else if phases.contains(where: { $0.1 == .starting }) {
            status = "starting"
        } else {
            status = "ok"
        }
        var body: [String: JSONValue] = ["status": .string(status), "version": .string(Self.version)]
        // The same answer for everyone, whatever they send (a token must not tell whether it is valid). The state of
        // each vault is for the monitoring token only.
        if monitoringAuthorized(request) {
            var vaults: [String: JSONValue] = [:]
            for (name, phase) in phases {
                switch phase {
                case .ready: vaults[name] = "ok"
                case .starting: vaults[name] = "starting"
                case .failed: vaults[name] = "error"
                }
            }
            body["vaults"] = .object(vaults)
        }
        // The reason of a failure is in the log.
        return json(status == "ok" ? .ok : .serviceUnavailable, .object(body))
    }

    private func mcpRequest(_ request: Request, _ route: Route) async throws -> Response {
        if let service = route.service, let session = toolSession(request, route) {
            return try await mcpRequest(request, route, service, session.token, session.endpoint)
        }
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
            return try await mcpRequest(request, route, service, token, service.mcp)
        case .get:
            // The server never opens a stream of its own (the transport allows that).
            guard let (_, token) = authenticated(request, route, basic: false) else {
                return refusal(request, route, basic: false)
            }
            if let limited = admit(token, scope: .mcp) { return limited }
            return Response(status: .methodNotAllowed, headers: [.allow: "POST, DELETE"])
        case .delete:
            guard let (service, token) = authenticated(request, route, basic: false) else {
                return refusal(request, route, basic: false)
            }
            if let limited = admit(token, scope: .mcp) { return limited }
            guard let id = request.headers[Self.sessionHeader], await service.mcp.close(sessionID: id, token: token)
            else { return Response(status: .notFound) }
            return Response(status: .noContent)
        default:
            return Response(status: .notFound)
        }
    }

    /// The running agent session whose token the request carries (docs/13, "Note62 tools").
    func toolSession(_ request: Request, _ route: Route) -> ACPToolSession? {
        guard let vault = route.service?.name else { return nil }
        return agents.toolSessions.session(authorization: request.headers[.authorization], vault: vault)
    }

    /// A POST of an authenticated client to the tools of `endpoint`.
    private func mcpRequest(
        _ request: Request, _ route: Route, _ service: VaultService, _ token: AccessToken, _ endpoint: MCPEndpoint
    ) async throws -> Response {
        guard request.method == .post else { return Response(status: .methodNotAllowed, headers: [.allow: "POST"]) }
        if let limited = admit(token, scope: .mcp) { return limited }
        guard case .ready = await service.state.phase else { return notReady() }
        let buffer = try await request.body.collect(upTo: Self.maxBodyBytes)
        let reply = await endpoint.post(
            body: Data(buffer.readableBytesView), token: token, sessionID: request.headers[Self.sessionHeader],
            address: publicAddress(of: request, route))
        var headers = HTTPFields()
        if let id = reply.sessionID { headers[Self.sessionHeader] = id }
        guard let body = reply.body else {
            return Response(status: HTTPResponse.Status(code: reply.status), headers: headers)
        }
        headers[.contentType] = "application/json"
        return Response(
            status: HTTPResponse.Status(code: reply.status), headers: headers,
            body: .init(byteBuffer: ByteBuffer(bytes: body)))
    }

    private func davRequest(
        _ request: Request, _ route: Route, prefix: (announced: [String], configured: [String])
    ) async -> Response {
        guard let (service, token) = authenticated(request, route, basic: true) else {
            return refusal(request, route, basic: true)
        }
        if let limited = admit(token, scope: .dav) { return limited }
        guard let dav = service.dav else { return Response(status: .notFound) }
        let base = route.base + "/dav"
        // The destination of a MOVE must lie in the same vault.
        let owner = service
        let resolve: @Sendable (String) -> String? = { [self] path in
            let target = self.route(path: path, prefix: prefix)
            guard target.service === owner, target.rest.first == "dav", !target.malformed else { return nil }
            return target.rest.dropFirst().joined(separator: "/")
        }
        return await dav.handle(
            request, token: token, path: route.rest.dropFirst().joined(separator: "/"), base: base,
            resolveDestination: resolve)
    }

    func unauthorized() -> Response {
        var response = json(.unauthorized, ["error": "unauthorized"])
        response.headers[.wwwAuthenticate] = "Bearer realm=\"note62d\""
        return response
    }

    func notReady() -> Response {
        var response = json(.serviceUnavailable, ["error": "the vault is being indexed"])
        response.headers[.retryAfter] = "5"
        return response
    }

    func json(_ status: HTTPResponse.Status, _ value: JSONValue) -> Response {
        Response(
            status: status, headers: [.contentType: "application/json"],
            body: .init(byteBuffer: ByteBuffer(bytes: value.serialized())))
    }
}

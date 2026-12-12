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
        // The vaults are checked against one another before anything is created or opened: two vaults that would
        // share a folder or an index must stop the start, and a refused start leaves nothing on the disk. The first
        // check needs no vault id (the folders and the indexes the configuration names); the default index folder
        // depends on the id, so it is checked once the vaults are open.
        for entry in configuration.vaults {
            let manifest = URL(fileURLWithPath: entry.path, isDirectory: true).appendingPathComponent(
                ".note62/vault.json")
            if !configuration.allowInit && !FileManager.default.fileExists(atPath: manifest.path) {
                throw ConfigurationError(
                    "\(entry.path) is not a Note62 vault (no .note62/vault.json). "
                        + "Open it in Note62 first or set allow_init.")
            }
        }
        let opened = try Self.openVaults(configuration)
        let services = try opened.map {
            try VaultService(
                configuration: $0.configuration, vault: $0.vault, indexDirectory: $0.index, stateDirectory: $0.state,
                server: configuration, extraTools: extraTools, log: log)
        }
        self.services = services
        servicesByName = Dictionary(uniqueKeysWithValues: services.map { ($0.name, $0) })
        defaultService = configuration.defaultVault.flatMap { name in services.first { $0.name == name } }
    }

    /// Opens the vaults of a configuration after the checks that keep them apart (no vault inside another, no shared
    /// index or state folder, no state folder inside a vault or an index). `note62d restore` runs the same checks.
    static func openVaults(_ configuration: ServerConfiguration) throws -> [OpenedVault] {
        try Self.checkIsolation(
            configuration.vaults.map {
                VaultPlace(
                    name: $0.name, root: URL(fileURLWithPath: $0.path, isDirectory: true),
                    index: $0.indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) })
            })
        var opened: [OpenedVault] = []
        for entry in configuration.vaults {
            let vault = try Vault.open(at: URL(fileURLWithPath: entry.path, isDirectory: true))
            let directory =
                try entry.indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? Self.defaultIndexDirectory(
                    vaultID: vault.id, name: entry.name, shared: configuration.vaults.count > 1)
            opened.append(
                OpenedVault(
                    configuration: entry, vault: vault, index: directory,
                    state: try Self.stateDirectory(for: entry, vault: vault, shared: configuration.vaults.count > 1)))
        }
        try Self.checkIsolation(
            opened.map {
                VaultPlace(name: $0.configuration.name, root: $0.vault.rootURL, index: $0.index, state: $0.state)
            })
        return opened
    }

    /// Where the index of a vault lives when the configuration does not say. The folder of the vault's own id is used
    /// as before (`Application Support/Note62/<vaultID>/`), but with several vaults the name is part of the folder
    /// too: a copy of a vault has the same id, and two vaults must never share an index.
    static func defaultIndexDirectory(vaultID: UUID, name: String, shared: Bool, base: URL? = nil) throws -> URL {
        let single =
            try base.map { $0.appendingPathComponent(vaultID.uuidString).appendingPathComponent("index") }
            ?? VaultIndex.defaultDirectory(for: vaultID)
        return shared ? single.deletingLastPathComponent().appendingPathComponent("index-" + name) : single
    }

    /// Where the version history and the audit log of a vault live (see ``VaultState``).
    static func stateDirectory(for entry: VaultConfiguration, vault: Vault, shared: Bool) throws -> URL {
        let index =
            try entry.indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? defaultIndexDirectory(vaultID: vault.id, name: entry.name, shared: shared)
        return VaultState.defaultDirectory(
            configured: entry.stateDirectory, index: index, indexIsDefault: entry.indexDirectory == nil,
            name: entry.name, shared: shared)
    }

    struct OpenedVault {
        var configuration: VaultConfiguration
        var vault: Vault
        var index: URL
        var state: URL
    }

    struct VaultPlace {
        var name: String
        var root: URL
        /// Where the index lives, when that is known.
        var index: URL?
        /// Where the history and the audit log live, when that is known.
        var state: URL?
    }

    /// The components of a path with its symbolic links resolved: the nearest folder that exists is resolved with
    /// `realpath`, the rest (not created yet) is appended. On macOS the file systems ignore case and normalization,
    /// so the names are compared in that spelling-free form.
    static func canonicalComponents(_ url: URL) -> [String] {
        // Walked from the root: every component that exists is resolved (links included) before the next one is
        // looked at, so `link/..` goes to the parent of what the link points to, not to the parent of the link.
        var resolved = URL(fileURLWithPath: "/")
        for part in url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init) {
            if part == "." { continue }
            if part == ".." {
                resolved.deleteLastPathComponent()
                continue
            }
            let next = resolved.appendingPathComponent(part)
            resolved = FileManager.default.fileExists(atPath: next.path) ? next.resolvingSymlinksInPath() : next
        }
        let parts = resolved.pathComponents
        #if canImport(Darwin)
        return parts.map(DAVStore.key)
        #else
        return parts
        #endif
    }

    /// Refuses vaults inside one another, two vaults with the same index folder and an index folder inside the root of
    /// another vault (the other vault would index and serve it).
    static func checkIsolation(_ vaults: [VaultPlace]) throws {
        let roots = vaults.map { canonicalComponents($0.root) }
        let indexes = vaults.map { $0.index.map(canonicalComponents) }
        let states = vaults.map { $0.state.map(canonicalComponents) }
        // The audit log and the history must be out of reach of every client of every vault (WebDAV and the MCP tools
        // see everything inside a vault), and two vaults must not share them.
        for (number, state) in states.enumerated() {
            guard let state else { continue }
            for (other, root) in roots.enumerated() where state.starts(with: root) {
                throw ConfigurationError(
                    "The state folder (history and audit log) of the vault '\(vaults[number].name)' lies inside the "
                        + "vault '\(vaults[other].name)'. Set state_dir to a folder outside of every vault.")
            }
            // The index is a cache that can be deleted and rebuilt at any time; the history and the audit log are not.
            for (other, index) in indexes.enumerated() {
                guard let index, state.starts(with: index) else { continue }
                throw ConfigurationError(
                    "The state folder (history and audit log) of the vault '\(vaults[number].name)' is the index "
                        + "folder of '\(vaults[other].name)' or lies inside it, and the index can be deleted and "
                        + "rebuilt. Set state_dir to a folder of its own.")
            }
            for other in states.indices where other > number {
                if let theirs = states[other], theirs == state {
                    throw ConfigurationError(
                        "The vaults '\(vaults[number].name)' and '\(vaults[other].name)' would share one state "
                            + "folder; set a different state_dir for each.")
                }
            }
        }
        for first in vaults.indices {
            for second in vaults.indices where second > first {
                let a = roots[first]
                let b = roots[second]
                if a.starts(with: b) || b.starts(with: a) {
                    throw ConfigurationError(
                        "The vaults '\(vaults[first].name)' and '\(vaults[second].name)' are one inside the other "
                            + "(or the same folder).")
                }
                if let x = indexes[first], let y = indexes[second], x == y {
                    throw ConfigurationError(
                        "The vaults '\(vaults[first].name)' and '\(vaults[second].name)' would share one index "
                            + "folder; set a different index_dir for each.")
                }
            }
            for other in vaults.indices where other != first {
                if let index = indexes[other], index.starts(with: roots[first]) {
                    throw ConfigurationError(
                        "The index of the vault '\(vaults[other].name)' lies inside the vault '\(vaults[first].name)'.")
                }
            }
        }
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

    /// The HTTP application over ``router()``, listening where the configuration says. The notifications of changes
    /// (`.note62d/notify`) are WebSockets, upgraded by ``webSocketRouter()`` before the request reaches the router.
    public func makeApplication() -> some ApplicationProtocol {
        Application(
            router: router(), server: .http1WebSocketUpgrade(webSocketRouter: webSocketRouter()),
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
        if !route.named, rest == ["healthz"], method == .get {
            return await health(request)
        }
        if route.malformed { return Response(status: .badRequest) }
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

    private func davRequest(
        _ request: Request, _ route: Route, prefix: (announced: [String], configured: [String])
    ) async -> Response {
        guard let (service, token) = authenticated(request, route, basic: true) else {
            return refusal(request, route, basic: true)
        }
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

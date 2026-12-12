import Foundation
import HTTPTypes
import Hummingbird
import IndexKit
import MCPKit
import TasksKit
import VaultKit

/// The headless server (docs/13): the vault, its index and the HTTP endpoints over them.
///
/// - `POST /mcp` – MCP over Streamable HTTP, bearer token (``MCPEndpoint``),
/// - `GET /ical/<token>/tasks.ics` and `tasks-vtodo.ics` – the iCal feeds (``CalendarEndpoint``),
/// - `GET /healthz` – is the server up and has it indexed the vault.
///
/// ``init(configuration:extraTools:log:)`` opens the vault and the index, ``router()`` makes the routes (the tests
/// use it without a socket), ``run()`` serves until the process is stopped and keeps the index up to date.
public final class NoteServer: Sendable {
    public static let version = "0.1.0"

    public let configuration: ServerConfiguration
    public let vault: Vault
    public let index: VaultIndex
    public let state: ServerState
    private let authenticator: TokenAuthenticator
    private let mcp: MCPEndpoint
    private let calendar: CalendarEndpoint
    private let log: @Sendable (String) -> Void

    typealias Context = BasicRequestContext

    static let sessionHeader = HTTPField.Name("Mcp-Session-Id")!
    static let maxBodyBytes = 1_048_576 + 4096

    /// - Parameter extraTools: tools added to the read-only note tools; a tool that is not read-only is offered
    ///   only to tokens with the write permission (the tests use this, the write tools come with a later issue).
    public init(
        configuration: ServerConfiguration, extraTools: [MCPTool] = [],
        log: @escaping @Sendable (String) -> Void = { message in
            FileHandle.standardError.write(Data(("note62d: " + message + "\n").utf8))
        }
    ) throws {
        self.configuration = configuration
        self.log = log
        let root = URL(fileURLWithPath: configuration.vaultPath, isDirectory: true)
        let manifest = root.appendingPathComponent(".note62/vault.json").path
        if !configuration.allowInit && !FileManager.default.fileExists(atPath: manifest) {
            throw ConfigurationError(
                "\(configuration.vaultPath) is not a Note62 vault (no .note62/vault.json). "
                    + "Open it in Note62 first or set allow_init.")
        }
        vault = try Vault.open(at: root)
        index = try VaultIndex.open(
            vault: vault, directory: configuration.indexDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) })
        state = ServerState()
        authenticator = TokenAuthenticator(tokens: configuration.tokens)
        var notes = NoteToolsConfiguration(vault: vault, index: index, excludedFolders: configuration.excludedFolders)
        notes.timeZone = configuration.timeZone
        mcp = MCPEndpoint(
            tools: readOnlyNoteTools(notes) + extraTools,
            info: MCPServerInfo(name: "note62d", title: "Note62", version: Self.version),
            instructions: """
                Access to a Note62 vault of Markdown notes. Use search_notes to find notes, read_note to read one \
                (long notes come in parts), list_notes to browse folders, get_backlinks for links between notes and \
                list_tasks for the tasks. Locked notes cannot be read.
                """,
            log: log)
        calendar = CalendarEndpoint(
            feeds: configuration.feeds, index: index, vaultName: vault.name, timeZone: configuration.timeZone,
            excludedFolders: configuration.excludedFolders, state: state, access: NoteAccess(configuration: notes))
    }

    // MARK: Running

    /// Serves until the process gets SIGINT or SIGTERM. The vault is indexed in the background.
    public func run() async throws {
        let application = makeApplication()
        log("listening on \(configuration.host):\(configuration.port), vault \(vault.name)")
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

    /// Indexes the vault, then follows its changes until the task is cancelled. The watcher is armed before the
    /// first scan, so a change made during the scan is not lost (a `rescan` or the slow safety sync catches the rest).
    public func indexAndWatch() async {
        let indexer = VaultIndexer(vault: vault, index: index)
        let watcher = vault.makeWatcher()
        let state = state
        let log = log
        await withTaskCancellationHandler {
            do {
                let stream = try watcher.startStream()
                let report = try await indexer.sync()
                log("index ready: \(report.added) added, \(report.updated) updated, \(report.removed) removed")
                await state.markReady()
                // Events can still be lost (the inotify watch limit, a network file system): compare the whole
                // vault now and then. A cheap run, it only looks at mtimes and sizes.
                let safety = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(600))
                        if Task.isCancelled { break }
                        if let report = try? await indexer.sync(), report.changedAnything { await state.noteChange() }
                    }
                }
                defer { safety.cancel() }
                await indexer.follow(stream) { result in
                    switch result {
                    case .success(let report):
                        if report.changedAnything { Task { await state.noteChange() } }
                    case .failure(let error):
                        log("index update failed: \(error)")
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                log("indexing failed: \(error)")
                await state.markFailed("\(error)")
            }
        } onCancel: {
            watcher.stop()
        }
        watcher.stop()
    }

    /// Indexes the vault once and marks the server ready, without a watcher (for the tests).
    public func synchronize() async throws {
        _ = try await VaultIndexer(vault: vault, index: index).sync()
        await state.markReady()
    }

    // MARK: Routes

    public func router() -> Router<BasicRequestContext> {
        let router = Router<BasicRequestContext>()
        router.get("healthz") { [self] _, _ in await health() }
        router.post("mcp") { [self] request, _ in try await postMCP(request) }
        router.get("mcp") { [self] request, _ in
            // The server never opens a stream of its own (the transport allows that).
            guard authorize(request) != nil else { return unauthorized() }
            return Response(status: .methodNotAllowed, headers: [.allow: "POST, DELETE"])
        }
        router.delete("mcp") { [self] request, _ in
            guard let token = authorize(request) else { return unauthorized() }
            guard let id = request.headers[Self.sessionHeader], await mcp.close(sessionID: id, token: token) else {
                return Response(status: .notFound)
            }
            return Response(status: .noContent)
        }
        router.get("ical/:token/tasks.ics") { [self] request, context in
            try await feed(request, context, variant: .event)
        }
        router.get("ical/:token/tasks-vtodo.ics") { [self] request, context in
            try await feed(request, context, variant: .todo)
        }
        return router
    }

    private func health() async -> Response {
        switch await state.phase {
        case .ready:
            return json(.ok, ["status": "ok", "version": .string(Self.version)])
        case .starting:
            return json(.serviceUnavailable, ["status": "starting", "version": .string(Self.version)])
        case .failed:
            // The reason is in the log; the endpoint has no login, so it says nothing about the vault.
            return json(.serviceUnavailable, ["status": "error", "version": .string(Self.version)])
        }
    }

    private func authorize(_ request: Request) -> AccessToken? {
        authenticator.authenticate(authorization: request.headers[.authorization])
    }

    private func postMCP(_ request: Request) async throws -> Response {
        guard
            originAllowed(
                origin: request.headers[.origin], host: request.head.authority, allowed: configuration.allowedOrigins)
        else { return json(.forbidden, ["error": "origin not allowed"]) }
        guard let token = authorize(request) else { return unauthorized() }
        guard case .ready = await state.phase else { return notReady() }
        let buffer = try await request.body.collect(upTo: Self.maxBodyBytes)
        let reply = await mcp.post(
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
    }

    private func feed(_ request: Request, _ context: Context, variant: ICalVariant) async throws -> Response {
        // An unknown or missing token is a 404, so the URL does not say whether a feed exists.
        guard let secret = context.parameters.get("token"), let feed = await calendar.feed(forSecret: secret)
        else { return Response(status: .notFound) }
        guard case .ready = await state.phase else { return notReady() }
        let rendered = try await calendar.render(feed, variant: variant)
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

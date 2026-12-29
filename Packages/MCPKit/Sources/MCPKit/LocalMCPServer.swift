import Foundation

/// How a client reaches the local MCP server: the URL and the token. The settings of the app show it, and the
/// ACP client passes it to an agent in `session/new` (docs/08).
public struct MCPServerDescription: Sendable, Hashable {
    /// The name the clients list the server under.
    public static let serverName = "note62"

    public var name: String
    public var url: URL
    public var token: String

    public init(name: String = Self.serverName, url: URL, token: String) {
        self.name = name
        self.url = url
        self.token = token
    }

    public var authorizationHeader: String { "Bearer \(token)" }

    /// The entry of `mcpServers` of ACP `session/new` for a server over HTTP (`type: "http"` with `headers`).
    public var acpServer: JSONValue {
        [
            "type": "http", "name": .string(name), "url": .string(url.absoluteString),
            "headers": [["name": "Authorization", "value": .string(authorizationHeader)]],
        ]
    }

    /// A client the settings can write the configuration for.
    public enum Client: String, Sendable, CaseIterable, Identifiable {
        case claudeCode
        case claudeDesktop

        public var id: String { rawValue }
    }

    /// The configuration to paste into the client, as JSON with the token in it.
    ///
    /// Claude Code takes a remote server directly (`.mcp.json` or `~/.claude.json`). Claude Desktop only starts
    /// servers as commands (`claude_desktop_config.json`), so it goes through the `mcp-remote` bridge; the header
    /// value is passed in the environment, because a space inside an argument is a problem on some systems.
    public func clientConfiguration(for client: Client) -> String {
        let entry: JSONValue
        switch client {
        case .claudeCode:
            entry = [
                "type": "http", "url": .string(url.absoluteString),
                "headers": ["Authorization": .string(authorizationHeader)],
            ]
        case .claudeDesktop:
            entry = [
                "command": "npx",
                "args": [
                    "-y", "mcp-remote", .string(url.absoluteString), "--allow-http", "--header",
                    "Authorization:${N62_AUTH}",
                ],
                "env": ["N62_AUTH": .string(authorizationHeader)],
            ]
        }
        return JSONValue.object(["mcpServers": .object([name: entry])]).prettyPrinted()
    }
}

/// A program outside the app with a token of its own (docs/08): its name is what the audit log and the version history
/// show for its writes.
public struct MCPNamedClient: Sendable, Equatable {
    public var name: String
    public var token: String
    /// The permission "Journals: names and new entries" (``NoteToolsConfiguration/mayAddToJournals``).
    public var mayAddToJournals: Bool

    public init(name: String, token: String, mayAddToJournals: Bool = false) {
        self.name = name
        self.token = token
        self.mayAddToJournals = mayAddToJournals
    }
}

/// The MCP server of the app: a loopback HTTP listener, the token and the tools over the vault that is open.
/// The app creates one, starts it when the user turns the server on and gives it the vault (and its live index)
/// that is open now.
public final class LocalMCPServer: @unchecked Sendable {
    /// The port the app uses unless the user picks another one. A stable port keeps the configuration of the
    /// clients valid across runs.
    public static let defaultPort: UInt16 = 47_262
    public static let info = MCPServerInfo(name: "note62", title: "Note62", version: "0.1.0")

    private let endpoint: MCPHTTPEndpoint
    private let listener: LoopbackHTTPListener
    private let lock = NSLock()
    private var currentToken: String?
    private var clients: [MCPNamedClient] = []
    /// What ``setVault(_:writes:)`` serves now; the named clients get the same.
    private var served: (notes: NoteToolsConfiguration, writes: NoteWriteConfiguration?)?

    /// - Parameters:
    ///   - token: the shared token of the programs outside the app; `nil` lets in only the scoped tokens of the agents of
    ///     the app (``setScopedVault(token:_:writes:)``), the server then runs for them alone (#909).
    ///   - port: `0` picks a free port (tests).
    public init(
        token: String?, port: UInt16 = LocalMCPServer.defaultPort, log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        currentToken = token
        endpoint = MCPHTTPEndpoint(token: token)
        listener = LoopbackHTTPListener(port: port) { [endpoint] request in await endpoint.handle(request) }
        self.log = log
    }

    private let log: @Sendable (String) -> Void

    /// Starts listening on `127.0.0.1`; returns the port. Throws ``LoopbackListenerError`` when it is taken.
    @discardableResult
    public func start() throws -> UInt16 { try listener.start() }

    public func stop() {
        listener.stop()
        endpoint.setServerFactory(nil)
        endpoint.removeAllScopes()
        lock.withLock {
            clients = []
            served = nil
        }
    }

    public var isRunning: Bool { listener.port != nil }
    public var port: UInt16? { listener.port }
    /// The address the listener is bound to (the loopback address, always).
    public var address: (host: String, port: UInt16)? { listener.address }

    /// Gives the server a new shared token (`nil`: none). Clients that use the old one are refused from now on; the
    /// scoped tokens stay.
    public func setToken(_ token: String?) {
        lock.withLock { currentToken = token }
        endpoint.setToken(token)
    }

    /// The vault the tools work on, or `nil` when none is open (requests get "no vault is open"). The index is
    /// the one the app keeps current, so the answers follow the notes without a copy of their own. With `writes`
    /// (made for the same vault) the server also offers the tools that change notes; without it, it only reads.
    public func setVault(_ configuration: NoteToolsConfiguration?, writes: NoteWriteConfiguration? = nil) {
        endpoint.setServerFactory(configuration.map { factory(for: $0, writes: writes, actor: Self.sharedActor) })
        let clients = lock.withLock {
            served = configuration.map { ($0, writes) }
            return self.clients
        }
        for client in clients { serve(client) }
    }

    /// The named clients that are let in, each with its own token. They reach what the shared token reaches (the vault
    /// of ``setVault(_:writes:)``, the same tools and rules) and nothing else. A client that is not in the list any more
    /// is refused from now on; the sessions of the clients that stay as they were go on.
    public func setClients(_ new: [MCPNamedClient]) {
        let old = lock.withLock {
            defer { clients = new }
            return clients
        }
        for client in old where !new.contains(where: { $0.token == client.token }) {
            endpoint.setScope(token: client.token, factory: nil)
        }
        for client in new where !old.contains(client) { serve(client) }
    }

    private func serve(_ client: MCPNamedClient) {
        let actor = WriteActor(name: client.name, isNamedClient: true)
        // The only place that gives the permission for journals: a named client the user allowed it to.
        let served = lock.withLock { self.served }.map { shared in
            var own = shared
            own.notes.mayAddToJournals = client.mayAddToJournals
            own.writes?.notes.mayAddToJournals = client.mayAddToJournals
            return own
        }
        endpoint.setClient(
            token: client.token, factory: served.map { factory(for: $0.notes, writes: $0.writes, actor: actor) })
    }

    /// Binds the scoped `token` to a vault: a client that sends it reaches this vault only, whatever
    /// ``setVault(_:writes:)`` serves meanwhile (an agent started for one vault must not read another). `nil`
    /// revokes the token.
    public func setScopedVault(
        token: String, _ configuration: NoteToolsConfiguration?, writes: NoteWriteConfiguration? = nil
    ) {
        endpoint.setScope(
            token: token, factory: configuration.map { factory(for: $0, writes: writes, actor: Self.agentActor) })
    }

    /// The names the audit log shows for the writes of a client of the shared token and of an agent of the app.
    static let sharedActor = WriteActor(name: "mcp-client")
    static let agentActor = WriteActor(name: "app-agent")
    /// Names a client must not take: the log would show its writes as those of somebody else.
    public static let reservedNames = [sharedActor.name, agentActor.name]

    private func factory(
        for configuration: NoteToolsConfiguration, writes: NoteWriteConfiguration?, actor: WriteActor
    ) -> MCPHTTPEndpoint.ServerFactory {
        let access = NoteAccess(configuration: configuration)
        let tools =
            readOnlyNoteTools(configuration) + [vaultInstructionsTool(configuration)] + habitTools(configuration)
            + (writes.map { noteWriteTools($0, actor: actor) + habitWriteTools($0, actor: actor) } ?? [])
        let writable = writes != nil
        let log = log
        // The rules of the vault are read when a client connects, so a changed file reaches the next client.
        return {
            let rules = VaultInstructions.load(access: access, limit: VaultInstructions.maxServerCharacters)
            return MCPServer(
                info: Self.info, instructions: VaultInstructions.serverInstructions(writable: writable, rules: rules),
                tools: tools, log: log)
        }
    }

    /// How a client reaches the server with a scoped token; `nil` while it is not running.
    public func description(scopedToken token: String) -> MCPServerDescription? {
        guard let url else { return nil }
        return MCPServerDescription(url: url, token: token)
    }

    /// How a client with the shared token reaches the server; `nil` while it is not running or has no shared token.
    public var description: MCPServerDescription? {
        guard let url, let token = lock.withLock({ currentToken }) else { return nil }
        return MCPServerDescription(url: url, token: token)
    }

    /// The address of the endpoint; `nil` while the server is not running.
    private var url: URL? {
        guard let port = listener.port else { return nil }
        return URL(string: "http://\(LoopbackHTTPListener.host):\(port)\(MCPHTTPEndpoint.path)")
    }
}

/// What the server tells an agent about itself (`instructions` of `initialize`).
public let noteToolsInstructions = """
    Read-only access to a Note62 vault of Markdown notes. Use search_notes to find notes, read_note to read \
    one (long notes come in parts), list_notes to browse folders, get_backlinks for links between notes and \
    list_tasks for the tasks. Locked notes cannot be read.
    """

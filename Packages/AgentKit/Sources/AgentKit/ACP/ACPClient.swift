import Foundation
import VaultKit

/// Settings of the ACP client.
public struct ACPClientConfiguration: Sendable {
    /// What the client tells the agent about itself (`clientInfo`).
    public var clientName = "note62"
    public var clientTitle = "Note62"
    public var clientVersion = "0"
    /// `fs/read_text_file` refuses files above this size.
    public var maxReadBytes = 4 * 1_048_576
    /// After the task of `prompt` is cancelled, the client waits this long for the agent to end the turn with
    /// `cancelled`; then `prompt` returns `.cancelled` on its own.
    public var cancelGrace: Duration = .seconds(5)
    /// A local agent that has not ended the turn this long after `cancelGrace` expired is not answering: the
    /// connection is closed (the application then ends the process). Remote agents are left alone.
    public var endsUnresponsiveAgent = true
    /// A selection sent with a prompt is cut to this many characters.
    public var maxSelectionCharacters = 40_000
    /// The agent runs on a server over the vault copy there (docs/08, "Vzdálení agenti"): the client serves none of
    /// its file requests, advertises no `fs` capability, sends no local path (`cwd` is `/`, notes are named by their
    /// vault-relative path).
    public var isRemote = false

    public init() {}
}

/// A client of the Agent Client Protocol (version 1): Note62 is the editor, the agent is a separate process
/// (docs/08, "ACP klient").
///
/// Without UI: the application starts a transport (`ACPAgentProcess` on macOS), calls `initialize`, `newSession` and
/// `prompt` and reads `events`. The agent runs with full rights (docs/08, "Plná práva"): the client asks nobody and
/// restricts nothing.
///
/// - `session/request_permission` is answered with an allowing option at once (`allow_always`, else `allow_once`).
/// - `fs/read_text_file` and `fs/write_text_file` work on any text file of the vault; the write goes through
///   `Vault.writeNote`, the path of the editor, so open notes and the index follow. Only what the agent must not see
///   at all stays out of reach (outside the vault, ignored paths, `.note62/`, folders excluded from agents, locked
///   notes; docs/08 "Soukromí").
/// - It advertises `fs.readTextFile` and `fs.writeTextFile` and **not** `terminal`; every `terminal/*` request is
///   answered with "method not found".
public actor ACPClient {
    struct SessionState {
        var promptActive = false
        /// `session/prompt` is on its way and not answered: the turn of the protocol, narrower than `promptActive`
        /// (which also covers the baseline before it and the settling after it).
        var inTurn = false
        /// The `messageId` of the last message chunk of the running turn (a new one starts another message).
        var lastMessageID: String?
        /// The grace period after a cancel expired and the agent had not answered `session/prompt`.
        var unresponsive = false
        /// Which prompt of the session runs (a timer of an earlier one must not mark the later one).
        var promptNumber = 0
        /// The `session/prompt` request of the running turn: cancelling it ends the turn on the client.
        var promptRequest: Task<JSONValue, any Error>?
        /// Set by `cancel` during a turn: writes asked for after it are refused.
        var cancelling = false
        var modes: ACPSessionModes?
        /// `session/load` is running: the agent replays the conversation as updates, which the panel already has.
        var replaying = false
        /// The mode the agent announced while it replayed a loaded session.
        var replayedMode: String?
        /// The options the agent announced (`ACPConfigOption`).
        var configOptions: [ACPConfigOption] = []
    }

    /// Updates, the notes the agent read or wrote and the end of the connection. Has one consumer.
    public nonisolated let events: AsyncStream<ACPEvent>

    let connection: ACPConnection
    let eventSink: AsyncStream<ACPEvent>.Continuation
    let access: AgentNoteAccess
    public nonisolated let configuration: ACPClientConfiguration
    let rootPath: String
    let rootPaths: [[String]]
    var initializeResult: ACPInitializeResult?
    private var initializing = false
    var sessions: [ACPSessionID: SessionState] = [:]
    var closed = false
    /// The end of the connection in progress (`connectionEnded`), for a second caller to wait for.
    var endTask: Task<Void, Never>?
    /// Test hook: runs when the end of the connection is handled, before the end is announced.
    var beforeConnectionEnded: (@Sendable () async -> Void)?

    func setBeforeConnectionEnded(_ hook: (@Sendable () async -> Void)?) {
        beforeConnectionEnded = hook
    }

    /// - Parameters:
    ///   - transport: the channel to the agent.
    ///   - access: what the agent may see; its vault is the working directory of the sessions.
    public init(
        transport: any ACPTransport, access: AgentNoteAccess,
        configuration: ACPClientConfiguration = ACPClientConfiguration()
    ) {
        let (stream, sink) = AsyncStream<ACPEvent>.makeStream(bufferingPolicy: .unbounded)
        events = stream
        eventSink = sink
        connection = ACPConnection(transport: transport) { sink.yield(.diagnostic($0)) }
        self.access = access
        self.configuration = configuration
        let root = access.vault.rootURL.standardizedFileURL
        rootPath = root.path
        // The root as it was given, with Foundation's resolution of links (it maps `/private/var` to `/var`) and with
        // the real path of the system (`realpath`), which is what a link inside the vault leads to.
        var roots = [VaultPath.components(root.path)]
        let candidates = [
            VaultPath.components(root.resolvingSymlinksInPath().path),
            Self.resolvingLinks(roots[0]).map { VaultPath.components($0.path) },
        ]
        for candidate in candidates.compactMap({ $0 }) where !roots.contains(candidate) { roots.append(candidate) }
        rootPaths = roots
    }

    /// The version and capabilities of the agent, once `initialize` has completed.
    public var agent: ACPInitializeResult? { initializeResult }

    // MARK: - Calls of the application

    /// `initialize`: the version and the capabilities. Must be the first call.
    public func initialize() async throws -> ACPInitializeResult {
        guard initializeResult == nil, !initializing else { throw ACPError.alreadyInitialized }
        initializing = true
        defer { initializing = false }
        await connection.start(
            handler: ClientHandler(client: self),
            onClose: { [weak self] reason in
                guard let self else { return }
                Task { await self.connectionEnded(reason) }
            })
        let params: JSONValue = [
            "protocolVersion": .int(acpProtocolVersion),
            "clientCapabilities": [
                "fs": [
                    "readTextFile": .bool(!configuration.isRemote),
                    "writeTextFile": .bool(!configuration.isRemote),
                ],
                "terminal": false,
            ],
            "clientInfo": [
                "name": .string(configuration.clientName), "title": .string(configuration.clientTitle),
                "version": .string(configuration.clientVersion),
            ],
        ]
        let result = try await connection.request("initialize", params)
        guard let version = result["protocolVersion"]?.intValue else {
            await connection.close()
            throw ACPError.malformed("The response to initialize has no protocol version.")
        }
        guard version == acpProtocolVersion else {
            await connection.close()
            throw ACPError.versionMismatch(agent: version, client: acpProtocolVersion)
        }
        var info: ACPAgentInfo?
        if let name = result["agentInfo"]?["name"]?.stringValue {
            info = ACPAgentInfo(
                name: name, title: result["agentInfo"]?["title"]?.stringValue,
                version: result["agentInfo"]?["version"]?.stringValue)
        }
        let parsed = ACPInitializeResult(
            protocolVersion: version, agentInfo: info, capabilities: ACPAgentCapabilities(result["agentCapabilities"]),
            authMethodIDs: (result["authMethods"]?.arrayValue ?? []).compactMap { $0["id"]?.stringValue })
        initializeResult = parsed
        return parsed
    }

    /// `session/new` with the vault root as the working directory.
    public func newSession(mcpServers: [ACPMCPServer] = []) async throws -> ACPSessionID {
        guard let initializeResult else { throw ACPError.notInitialized }
        let params = try sessionParams(mcpServers: mcpServers, capabilities: initializeResult.capabilities)
        let result = try await connection.request("session/new", params)
        guard let id = result["sessionId"]?.stringValue, !id.isEmpty else {
            throw ACPError.malformed("The response to session/new has no session id.")
        }
        var state = SessionState()
        state.configOptions = ACPConfigOption.list(response: result)
        sessions[id] = state
        adoptModes(of: id, from: result)
        return id
    }

    /// The response to prompt `number` arrived: what the agent sends from now on is outside the turn.
    private func endTurn(_ sessionID: ACPSessionID, prompt number: Int) {
        if sessions[sessionID]?.promptNumber == number { sessions[sessionID]?.inTurn = false }
    }

    /// `session/prompt`: sends the message and waits for the end of the turn. The updates arrive in `events` meanwhile.
    ///
    /// Cancelling the calling task cancels the turn (`cancel(session:)`) and the call returns `.cancelled` when the
    /// agent confirms it, or after `ACPClientConfiguration.cancelGrace`.
    public func prompt(session sessionID: ACPSessionID, _ blocks: [ACPPromptBlock]) async throws -> ACPStopReason {
        guard initializeResult != nil else { throw ACPError.notInitialized }
        guard sessions[sessionID] != nil else { throw ACPError.unknownSession(sessionID) }
        // One turn at a time on the client.
        guard !sessions.values.contains(where: \.promptActive) else { throw ACPError.promptInProgress }
        sessions[sessionID]?.promptActive = true
        sessions[sessionID]?.lastMessageID = nil
        sessions[sessionID]?.cancelling = false
        sessions[sessionID]?.unresponsive = false
        sessions[sessionID]?.promptNumber += 1
        let number = sessions[sessionID]?.promptNumber ?? 0
        defer {
            sessions[sessionID]?.promptActive = false
            sessions[sessionID]?.promptRequest = nil
        }
        // Cancelled before the prompt left: the agent has not got it, and it does not get it now.
        if sessions[sessionID]?.cancelling == true || Task.isCancelled {
            eventSink.yield(.turnEnded(sessionID: sessionID, .cancelled))
            return .cancelled
        }

        let connection = connection
        let params: JSONValue = ["sessionId": .string(sessionID), "prompt": .array(blocks.map(\.json))]
        sessions[sessionID]?.inTurn = true
        // The turn ends where the response is in the inbound order, so a message sent right after it is a note.
        let request = Task { [self] in
            try await connection.request("session/prompt", params) { [weak self] in
                await self?.endTurn(sessionID, prompt: number)
            }
        }
        sessions[sessionID]?.promptRequest = request
        let result: JSONValue
        do {
            defer { sessions[sessionID]?.inTurn = false }
            result = try await withTaskCancellationHandler {
                try await request.value
            } onCancel: {
                Task { await self.cancelWithGrace(sessionID, prompt: number) }
            }
        } catch is CancellationError {
            eventSink.yield(.turnEnded(sessionID: sessionID, .cancelled))
            // An agent that ignored the cancel for the whole grace period is stuck: it is cut off (the application
            // ends its process when it sees the end of the connection), so the next message starts a fresh one.
            if sessions[sessionID]?.unresponsive == true, configuration.endsUnresponsiveAgent, !configuration.isRemote {
                await shutdown(reason: "The agent did not stop when asked to and was ended.")
            }
            return .cancelled
        } catch {
            // The agent crashed or the connection broke. A failed prompt ends the turn too: this marks the end of its updates in the stream, so whoever reads `events`
            // knows it has them all before it reports the failure.
            eventSink.yield(.turnEnded(sessionID: sessionID, .other("error")))
            throw error
        }
        guard let reason = result["stopReason"]?.stringValue else {
            eventSink.yield(.turnEnded(sessionID: sessionID, .other("error")))
            throw ACPError.malformed("The response to session/prompt has no stop reason.")
        }
        let stop = ACPStopReason(wire: reason)
        // After the last update of the turn in the stream, so whoever reads `events` knows it has them all.
        eventSink.yield(.turnEnded(sessionID: sessionID, stop))
        return stop
    }

    /// `session/cancel`. The turn ends when the agent answers `session/prompt`.
    public func cancel(session sessionID: ACPSessionID) async {
        guard sessions[sessionID] != nil else { return }
        if sessions[sessionID]?.promptActive == true {
            sessions[sessionID]?.cancelling = true
            try? await connection.notify("session/cancel", ["sessionId": .string(sessionID)])
        }
    }

    /// Ends the connection (the agent sees the end of its input).
    public func shutdown() async {
        await shutdown(reason: "The connection was closed.")
    }

    func shutdown(reason: String) async {
        await connection.close()
        await connectionEnded(.disconnected(reason))
    }

    // MARK: - Requests and notifications of the agent

    fileprivate func handle(method: String, params: JSONValue?) async throws -> JSONValue {
        switch method {
        case "session/request_permission": return try await requestPermission(params)
        case "fs/read_text_file" where !configuration.isRemote: return try readTextFile(params)
        case "fs/write_text_file" where !configuration.isRemote: return try writeTextFile(params)
        default:
            // `terminal/*` too: the client has not advertised it.
            throw ACPError.rpc(code: ACPErrorCode.methodNotFound, message: "Method not found: \(method)")
        }
    }

    func invalid(_ message: String) -> ACPError {
        .rpc(code: ACPErrorCode.invalidParams, message: message)
    }

    func knownSession(_ params: JSONValue?) throws -> ACPSessionID {
        guard let id = params?["sessionId"]?.stringValue, sessions[id] != nil else {
            throw invalid("Unknown session.")
        }
        return id
    }

    /// `session/request_permission`: answered with an allowing option at once, without asking anybody (docs/08, "Plná
    /// práva"): `allow_always` when the agent offers it, else `allow_once`.
    private func requestPermission(_ params: JSONValue?) async throws -> JSONValue {
        let sessionID = try knownSession(params)
        let options = (params?["options"]?.arrayValue ?? []).compactMap { option -> ACPPermissionOption? in
            guard let id = option["optionId"]?.stringValue, let name = option["name"]?.stringValue else { return nil }
            return ACPPermissionOption(
                id: id, name: name, kind: ACPPermissionOptionKind(wire: option["kind"]?.stringValue ?? ""))
        }
        guard !options.isEmpty else { throw invalid("No permission options.") }
        // After Stop nothing is allowed any more (ACP: a cancelled turn answers pending requests `cancelled`).
        if sessions[sessionID]?.cancelling == true { return ["outcome": ["outcome": "cancelled"]] }
        let allowing =
            options.first { $0.kind == .allowAlways } ?? options.first { $0.kind == .allowOnce }
        guard let allowing else { return ["outcome": ["outcome": "cancelled"]] }
        return ["outcome": ["outcome": "selected", "optionId": .string(allowing.id)]]
    }

    // MARK: - Ending

    /// Hands the messages of the connection to the client without a retain cycle.
    private final class ClientHandler: ACPMessageHandler, @unchecked Sendable {
        weak var client: ACPClient?

        init(client: ACPClient) {
            self.client = client
        }

        func handleRequest(method: String, params: JSONValue?) async throws -> JSONValue {
            guard let client else { throw ACPError.disconnected("The client is gone.") }
            return try await client.handle(method: method, params: params)
        }

        func handleNotification(method: String, params: JSONValue?) async {
            await client?.handle(notification: method, params: params)
        }
    }
}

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
    /// `fs/write_text_file` refuses content above this many characters.
    public var maxWriteCharacters = 500_000
    /// After the task of `prompt` is cancelled, the client waits this long for the agent to end the turn with
    /// `cancelled`; then `prompt` returns `.cancelled` on its own.
    public var cancelGrace: Duration = .seconds(5)
    /// A local agent that has not ended the turn this long after `cancelGrace` expired is not answering: the
    /// connection is closed (the application then ends the process). Remote agents are left alone.
    public var endsUnresponsiveAgent = true
    /// How long the end of a turn (and of the connection) waits for the comparison of the vault. A slower one goes on
    /// in the background and announces its result when done; the turn does not wait for it.
    public var settleTimeout: Duration = .seconds(5)
    /// More permission requests than this in `permissionRequestWindow` are a flood (an agent that asks again right
    /// after every answer): they are answered as cancelled and the turn is cancelled.
    public var permissionRequestLimit = 50
    public var permissionRequestWindow: Duration = .seconds(10)
    /// A selection sent with a prompt is cut to this many characters.
    public var maxSelectionCharacters = 40_000
    /// Whether `fs/write_text_file` makes proposals. Off, the client does not advertise the capability and refuses
    /// the request (the permission level "Read" of the settings).
    public var allowsWrites = true
    /// The agent runs on a server over the vault copy there (docs/08, "Vzdálení agenti"): the client serves none of
    /// its file requests, advertises no `fs` capability, sends no local path (`cwd` is `/`, notes are named by their
    /// vault-relative path) and keeps the permission requests as for a local agent.
    public var isRemote = false

    public init() {}
}

/// A client of the Agent Client Protocol (version 1): Note62 is the editor, the agent is a separate process
/// (docs/08, "ACP klient").
///
/// Without UI: the application starts a transport (`ACPAgentProcess` on macOS), calls `initialize`, `newSession` and
/// `prompt`, reads `events`, answers permission requests through its `ACPPermissionHandler` and approves or
/// rejects the proposals that `fs/write_text_file` creates.
///
/// Rules the client keeps whatever the agent asks for:
/// - It advertises `fs.readTextFile` and `fs.writeTextFile` and **not** `terminal`; every `terminal/*` request is
///   answered with "method not found".
/// - `fs/read_text_file` reads through the vault and refuses everything outside it, ignored paths, `.note62/`,
///   folders excluded from agents and locked notes (`AgentNoteAccess`, docs/08 "Soukromí").
/// - `fs/write_text_file` never writes to the disk. It creates an `EditProposal` (the same as `propose_edit`) and
///   answers the agent only when the user approves it (success) or rejects it (an error).
/// - A permission request without a valid choice of the user is answered as cancelled, never as approval.
public actor ACPClient {
    struct PermissionWait {
        let resolver: OneShot<ACPPermissionDecision>
        let task: Task<Void, Never>
    }

    struct SessionState {
        var promptActive = false
        /// When the agent asked for permission lately (within `permissionRequestWindow`).
        var permissionRequests: [ContinuousClock.Instant] = []
        /// The flood of permission requests of this turn was reported and the turn cancelled.
        var throttled = false
        /// The grace period after a cancel expired and the agent had not answered `session/prompt`.
        var unresponsive = false
        /// Which prompt of the session runs (a timer of an earlier one must not mark the later one).
        var promptNumber = 0
        /// The `session/prompt` request of the running turn: cancelling it ends the turn on the client.
        var promptRequest: Task<JSONValue, any Error>?
        /// Set by `cancel` during a turn: writes asked for after it are refused.
        var cancelling = false
        var proposals: Set<UUID> = []
        var permissions: [UUID: PermissionWait] = [:]
        var modes: ACPSessionModes?
        var modeIntent: ACPModeIntent?
        /// How many times the agent was put back into its mode during this turn.
        var modeRestores = 0
        /// `session/load` is running: the agent replays the conversation as updates, which the panel already has.
        var replaying = false
        /// The mode the agent announced while it replayed a loaded session.
        var replayedMode: String?
        /// The options the agent announced (`ACPConfigOption`).
        var configOptions: [ACPConfigOption] = []
    }

    /// Updates, proposals, outside changes and the end of the connection. Has one consumer.
    public nonisolated let events: AsyncStream<ACPEvent>

    let connection: ACPConnection
    let eventSink: AsyncStream<ACPEvent>.Continuation
    let access: AgentNoteAccess
    let proposals: ProposalStore
    private let permissionHandler: any ACPPermissionHandler
    let configuration: ACPClientConfiguration
    let rootPath: String
    let rootPaths: [[String]]
    var initializeResult: ACPInitializeResult?
    private var initializing = false
    var sessions: [ACPSessionID: SessionState] = [:]
    var appliedTexts: [String: String] = [:]
    /// Test hook: runs after the notes were read at the start of a turn, before the prompt is sent.
    var afterCaptureHook: (@Sendable () async -> Void)?
    /// Notes the snapshot treats as unopenable besides those that really are (set by tests only).
    var unreadableNotes: Set<String> = []
    /// Notes the final comparison treats as unopenable besides those that really are (set by tests only).
    var unreadableNotesAtEnd: Set<String> = []
    /// Folders the comparison counts as unreadable besides those the scan reports (set by tests only).
    var unreadableFolders: [String] = []
    /// The notes before the running turn, and what the last turn changed outside ACP (`ACPChangeTracker.swift`).
    var baseline: ACPBaseline?
    var settled: [String: ACPFileChange] = [:]
    var changeLimits = ACPChangeLimits()
    /// The comparison that is running; whoever needs the changes (the end of the turn, the end of the connection) waits for it.
    var settling: Task<Void, Never>?
    /// Counts the baselines: a comparison that finishes late announces its result only when no newer turn began.
    var turnEpoch = 0
    /// The baseline is being captured: edits of the person are noted already.
    var capturing = false
    var userEdited: Set<String> = []
    /// The text of each of those saves (normalized), kept for the turn: the cache of own writes forgets after a while.
    var editorTexts: [String: String] = [:]
    private var ownProposals: [UUID: String] = [:]
    var closed = false
    /// The end of the connection in progress (`connectionEnded`), for a second caller to wait for.
    var endTask: Task<Void, Never>?
    /// Test hook: runs right after a proposal of `fs/write_text_file` is made.
    var afterProposalCreated: (@Sendable () async -> Void)?

    func setAfterProposalCreated(_ hook: (@Sendable () async -> Void)?) {
        afterProposalCreated = hook
    }

    /// Test hook: runs when the end of the connection is handled, before the proposals are rejected.
    var beforeConnectionEnded: (@Sendable () async -> Void)?

    func setBeforeConnectionEnded(_ hook: (@Sendable () async -> Void)?) {
        beforeConnectionEnded = hook
    }

    /// - Parameters:
    ///   - transport: the channel to the agent.
    ///   - access: what the agent may see; its vault is the working directory of the sessions.
    ///   - proposals: where the writes of the agent become proposals. Share it with the rest of the agent panel.
    ///   - permissionHandler: asks the user.
    public init(
        transport: any ACPTransport, access: AgentNoteAccess, proposals: ProposalStore,
        permissionHandler: any ACPPermissionHandler = ACPDenyingPermissionHandler(),
        configuration: ACPClientConfiguration = ACPClientConfiguration()
    ) {
        let (stream, sink) = AsyncStream<ACPEvent>.makeStream(bufferingPolicy: .unbounded)
        events = stream
        eventSink = sink
        connection = ACPConnection(transport: transport) { sink.yield(.diagnostic($0)) }
        self.access = access
        self.proposals = proposals
        self.permissionHandler = permissionHandler
        self.configuration = configuration
        let root = access.vault.rootURL.standardizedFileURL
        rootPath = root.path
        var roots = [VaultPath.components(root.path)]
        let resolved = VaultPath.components(root.resolvingSymlinksInPath().path)
        if resolved != roots[0] { roots.append(resolved) }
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
                    "writeTextFile": .bool(configuration.allowsWrites && !configuration.isRemote),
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
    /// - Parameter disallowedTools: tools the agent is asked not to offer itself (`_meta.claudeCode.options`, which
    ///   Claude Code's adapter reads; other agents ignore it).
    public func newSession(
        mcpServers: [ACPMCPServer] = [], disallowedTools: [String] = []
    ) async throws -> ACPSessionID {
        guard let initializeResult else { throw ACPError.notInitialized }
        let params = try sessionParams(
            mcpServers: mcpServers, disallowedTools: disallowedTools, capabilities: initializeResult.capabilities)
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

    /// `session/prompt`: sends the message and waits for the end of the turn. The updates arrive in `events` meanwhile.
    ///
    /// Cancelling the calling task cancels the turn (`cancel(session:)`) and the call returns `.cancelled` when the
    /// agent confirms it, or after `ACPClientConfiguration.cancelGrace`.
    public func prompt(session sessionID: ACPSessionID, _ blocks: [ACPPromptBlock]) async throws -> ACPStopReason {
        guard initializeResult != nil else { throw ACPError.notInitialized }
        guard let state = sessions[sessionID] else { throw ACPError.unknownSession(sessionID) }
        // One turn at a time on the client: the baseline, the saves of the person, the approved writes and the changes
        // that can be undone belong to the turn, not to a session, so a second prompt would overwrite the first one's.
        guard !sessions.values.contains(where: \.promptActive) else { throw ACPError.promptInProgress }
        sessions[sessionID]?.promptActive = true
        sessions[sessionID]?.cancelling = false
        sessions[sessionID]?.throttled = false
        sessions[sessionID]?.unresponsive = false
        sessions[sessionID]?.promptNumber += 1
        let number = sessions[sessionID]?.promptNumber ?? 0
        defer {
            sessions[sessionID]?.promptActive = false
            sessions[sessionID]?.promptRequest = nil
        }
        await reapplyModeRestriction(sessionID)
        // What the notes are before the agent starts: the changes it makes with its own tools are shown against it.
        await captureBaseline()
        await afterCaptureHook?()
        // Cancelled while the notes were read: the agent has not got the prompt, and it does not get it now.
        if sessions[sessionID]?.cancelling == true || Task.isCancelled {
            await settleChanges(maxWait: configuration.settleTimeout)
            eventSink.yield(.turnEnded(sessionID: sessionID, .cancelled))
            return .cancelled
        }

        let connection = connection
        let params: JSONValue = ["sessionId": .string(sessionID), "prompt": .array(blocks.map(\.json))]
        let request = Task { try await connection.request("session/prompt", params) }
        sessions[sessionID]?.promptRequest = request
        let result: JSONValue
        do {
            result = try await withTaskCancellationHandler {
                try await request.value
            } onCancel: {
                Task { await self.cancelWithGrace(sessionID, prompt: number) }
            }
        } catch is CancellationError {
            await settleChanges(maxWait: configuration.settleTimeout)
            eventSink.yield(.turnEnded(sessionID: sessionID, .cancelled))
            // An agent that ignored the cancel for the whole grace period is stuck: it is cut off (the application
            // ends its process when it sees the end of the connection), so the next message starts a fresh one.
            if sessions[sessionID]?.unresponsive == true, configuration.endsUnresponsiveAgent, !configuration.isRemote {
                await shutdown(reason: "The agent did not stop when asked to and was ended.")
            }
            return .cancelled
        } catch {
            // The agent crashed or the connection broke: what it changed before that is told all the same. A failed
            // prompt ends the turn too: this marks the end of its updates in the stream, so whoever reads `events`
            // knows it has them all before it reports the failure.
            await settleChanges(maxWait: configuration.settleTimeout)
            eventSink.yield(.turnEnded(sessionID: sessionID, .other("error")))
            throw error
        }
        guard let reason = result["stopReason"]?.stringValue else {
            await settleChanges(maxWait: configuration.settleTimeout)
            eventSink.yield(.turnEnded(sessionID: sessionID, .other("error")))
            throw ACPError.malformed("The response to session/prompt has no stop reason.")
        }
        let stop = ACPStopReason(wire: reason)
        await settleChanges(maxWait: configuration.settleTimeout)
        // After the last update of the turn in the stream, so whoever reads `events` knows it has them all.
        eventSink.yield(.turnEnded(sessionID: sessionID, stop))
        return stop
    }

    /// `session/cancel`. Questions waiting for the user are answered as cancelled, and the writes waiting for
    /// approval are rejected, as the protocol demands. The turn ends when the agent answers `session/prompt`.
    public func cancel(session sessionID: ACPSessionID) async {
        guard sessions[sessionID] != nil else { return }
        if sessions[sessionID]?.promptActive == true {
            sessions[sessionID]?.cancelling = true
            try? await connection.notify("session/cancel", ["sessionId": .string(sessionID)])
        }
        if let waits = sessions[sessionID]?.permissions.values {
            for wait in waits {
                wait.resolver.resolve(.cancelled)
                wait.task.cancel()
            }
        }
        for id in sessions[sessionID]?.proposals ?? [] { try? await proposals.reject(id: id) }
    }

    /// Ends the connection (the agent sees the end of its input) and rejects what waits for approval.
    public func shutdown() async {
        await shutdown(reason: "The connection was closed.")
    }

    func shutdown(reason: String) async {
        await connection.close()
        await connectionEnded(.disconnected(reason))
    }

    /// The hook for changes the agent made with its own tools, outside ACP (docs/08, "Riziko"). The application
    /// passes in what its `VaultWatcher` reports. While a turn is running, changes that are not the result of an
    /// approved proposal of this client become an `ACPEvent.externalChange`; the panel offers to undo them from the
    /// version history. Between turns nothing is reported (the user's own edits are not the agent's).
    public func vaultDidChange(_ changes: [VaultChange]) {
        guard !closed else { return }
        trackUserEdits(changes)
        // What an approved write left in a note says "own write" only until the note changes to something else
        // (also between turns): later the same text is a different write, made by someone else.
        for change in changes {
            switch change {
            // Events may have been dropped: what an approved write left in a note stays while the note still has it.
            case .rescan: appliedTexts = appliedTexts.filter { isOwnWrite($0.key) }
            case .subtreeChanged(let path):
                appliedTexts = appliedTexts.filter { !VaultPath.isDescendant($0.key, of: path) || isOwnWrite($0.key) }
            case .changed(let path):
                let key = access.vault.actualPath(of: path)
                if appliedTexts[key] != nil, !isOwnWrite(key) { appliedTexts[key] = nil }
            }
        }
        guard sessions.values.contains(where: \.promptActive) else { return }
        var paths: [String] = []
        var rescan = false
        for change in changes {
            switch change {
            case .rescan:
                rescan = true
            case .subtreeChanged(let path):
                paths.append(path)
            case .changed(let path):
                if isOwnWrite(path) { continue }
                paths.append(path)
            }
        }
        if !paths.isEmpty || rescan {
            eventSink.yield(.externalChange(ACPExternalChange(paths: paths, needsRescan: rescan)))
        }
    }

    /// Remembers what an approved write left in the note, under the spelling of the file system: the comparison at
    /// the end of the turn uses the scanned paths.
    func rememberApplied(_ relative: String, text: String) {
        appliedTexts[access.vault.actualPath(of: relative)] = NoteText.normalized(text)
    }

    /// What an approved write left in the note at `path` (any spelling the volume treats as that note).
    func appliedText(for path: String) -> String? {
        appliedTexts.isEmpty ? nil : appliedTexts[access.vault.actualPath(of: path)]
    }

    /// The note is what an approved write of this client left in it.
    private func isOwnWrite(_ path: String) -> Bool {
        guard let applied = appliedText(for: path),
            let current = try? access.vault.readNote(at: path, maxBytes: configuration.maxReadBytes)
        else { return false }
        return NoteText.normalized(current) == applied
    }

    // MARK: - Requests and notifications of the agent

    fileprivate func handle(method: String, params: JSONValue?) async throws -> JSONValue {
        switch method {
        case "session/request_permission": return try await requestPermission(params)
        case "fs/read_text_file" where !configuration.isRemote: return try readTextFile(params)
        case "fs/write_text_file" where !configuration.isRemote: return try await writeTextFile(params)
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

    private func requestPermission(_ params: JSONValue?) async throws -> JSONValue {
        let sessionID = try knownSession(params)
        if await isPermissionFlood(sessionID) { return ["outcome": ["outcome": "cancelled"]] }
        guard let toolCall = ACPToolCall(params?["toolCall"]) else { throw invalid("Missing toolCall.") }
        let options = (params?["options"]?.arrayValue ?? []).compactMap { option -> ACPPermissionOption? in
            guard let id = option["optionId"]?.stringValue, let name = option["name"]?.stringValue else { return nil }
            return ACPPermissionOption(
                id: id, name: name, kind: ACPPermissionOptionKind(wire: option["kind"]?.stringValue ?? ""))
        }
        guard !options.isEmpty else { throw invalid("No permission options.") }

        let request = ACPPermissionRequest(sessionID: sessionID, toolCall: toolCall, options: options)
        let key = UUID()
        let resolver = OneShot<ACPPermissionDecision>()
        let handler = permissionHandler
        let task = Task { resolver.resolve(await handler.decide(request)) }
        sessions[sessionID]?.permissions[key] = PermissionWait(resolver: resolver, task: task)
        // A turn that was already cancelled gets no answer from the user.
        if sessions[sessionID]?.cancelling == true || closed {
            resolver.resolve(.cancelled)
            task.cancel()
        }
        let decision = await resolver.wait()
        task.cancel()
        sessions[sessionID]?.permissions[key] = nil

        if case .selected(let optionID) = decision, options.contains(where: { $0.id == optionID }) {
            return ["outcome": ["outcome": "selected", "optionId": .string(optionID)]]
        }
        return ["outcome": ["outcome": "cancelled"]]
    }

    private func requireWritesAllowed() throws {
        guard configuration.allowsWrites else {
            throw invalid("Writing is turned off in the settings (permission: read).")
        }
    }

    private func writeTextFile(_ params: JSONValue?) async throws -> JSONValue {
        let sessionID = try knownSession(params)
        try requireWritesAllowed()
        let relative = try relativePath(params?["path"]?.stringValue)
        guard let content = params?["content"]?.stringValue else { throw invalid("Missing content.") }
        guard sessions[sessionID]?.cancelling != true else {
            throw ACPError.rpc(code: ACPErrorCode.requestCancelled, message: "The turn was cancelled.")
        }
        guard AgentNoteAccess.isMarkdown(relative) else {
            throw invalid("Only Markdown notes (.md) can be written.")
        }
        guard access.canUse(relative) else { throw invalid(Self.unavailable) }
        guard content.count <= configuration.maxWriteCharacters else { throw invalid("The note would be too large.") }

        let current: String?
        do {
            current = try access.vault.readNote(at: relative, maxBytes: configuration.maxReadBytes)
        } catch VaultError.notFound {
            current = nil
        } catch {
            throw invalid(Self.unavailable)
        }
        if let current, current.hasPrefix("N62LOCK ") || current.utf8.count > configuration.maxReadBytes {
            throw invalid(Self.unavailable)
        }
        let base = current.map(NoteText.normalized) ?? ""
        let proposed = NoteText.normalized(content)
        if current != nil, base == proposed { return [:] }

        let proposal = await proposals.add(
            kind: current == nil ? .create : .edit, path: relative,
            summary: "The agent wants to write this file (ACP).",
            base: base, proposed: proposed)
        try await rejectIfEnded(proposal)
        ownProposals[proposal.id] = relative
        sessions[sessionID]?.proposals.insert(proposal.id)
        eventSink.yield(.proposalCreated(sessionID: sessionID, proposal))
        // The cancel may have come while the proposal was being made.
        if sessions[sessionID]?.cancelling == true { try? await proposals.reject(id: proposal.id) }

        let status = await proposals.waitForResolution(id: proposal.id)
        forgetIfResolved(proposal.id, status: status, in: sessionID)
        switch status {
        case .applied:
            if let written = access.writtenText(relative, maxBytes: configuration.maxReadBytes) {
                rememberApplied(relative, text: written)
            }
            return [:]
        case .rejected:
            throw ACPError.rpc(code: ACPErrorCode.internalError, message: "The user rejected the change.")
        case .conflicted:
            throw ACPError.rpc(
                code: ACPErrorCode.internalError, message: "The note changed meanwhile. Nothing was written.")
        case .pending, .none:
            // Cancelled while waiting: the proposal stays for the user, the agent gets no success.
            throw ACPError.rpc(code: ACPErrorCode.requestCancelled, message: "Request cancelled")
        }
    }

    /// Only a resolved proposal leaves the session. One whose wait was cancelled stays: the connection cancels the
    /// handlers before it handles its own end, and `connectionEnded` (which runs after that) must still find the
    /// proposal to reject it.
    private func forgetIfResolved(_ id: UUID, status: ProposalStatus?, in sessionID: ACPSessionID) {
        guard let status, status != .pending else { return }
        sessions[sessionID]?.proposals.remove(id)
    }

    /// The connection may have ended while a proposal was being made: `connectionEnded` did not know it, so it is
    /// rejected here and the agent gets no success.
    private func rejectIfEnded(_ proposal: EditProposal) async throws {
        await afterProposalCreated?()
        guard closed || Task.isCancelled else { return }
        try? await proposals.reject(id: proposal.id)
        throw ACPError.rpc(code: ACPErrorCode.requestCancelled, message: "Request cancelled")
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

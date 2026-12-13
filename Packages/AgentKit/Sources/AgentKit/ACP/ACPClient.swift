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
    private struct PermissionWait {
        let resolver: OneShot<ACPPermissionDecision>
        let task: Task<Void, Never>
    }

    private struct SessionState {
        var promptActive = false
        /// Set by `cancel` during a turn: writes asked for after it are refused.
        var cancelling = false
        var proposals: Set<UUID> = []
        var permissions: [UUID: PermissionWait] = [:]
        /// `session/load` is running: the agent replays the conversation as updates, which the panel already has.
        var replaying = false
    }

    /// Updates, proposals, outside changes and the end of the connection. Has one consumer.
    public nonisolated let events: AsyncStream<ACPEvent>

    private let connection: ACPConnection
    private let eventSink: AsyncStream<ACPEvent>.Continuation
    private let access: AgentNoteAccess
    private let proposals: ProposalStore
    private let permissionHandler: any ACPPermissionHandler
    let configuration: ACPClientConfiguration
    let rootPath: String
    private let rootPaths: [[String]]
    private var initializeResult: ACPInitializeResult?
    private var initializing = false
    private var sessions: [ACPSessionID: SessionState] = [:]
    private var appliedTexts: [String: String] = [:]
    private var ownProposals: [UUID: String] = [:]
    private var closed = false
    /// The end of the connection in progress (`connectionEnded`), for a second caller to wait for.
    private var endTask: Task<Void, Never>?
    /// Test hook: runs right after a proposal of `fs/write_text_file` is made.
    var afterProposalCreated: (@Sendable () async -> Void)?

    func setAfterProposalCreated(_ hook: (@Sendable () async -> Void)?) {
        afterProposalCreated = hook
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
    public func newSession(mcpServers: [ACPMCPServer] = []) async throws -> ACPSessionID {
        guard let initializeResult else { throw ACPError.notInitialized }
        let parameters = try sessionParameters(mcpServers: mcpServers, capabilities: initializeResult.capabilities)
        let result = try await connection.request("session/new", .object(parameters))
        guard let id = result["sessionId"]?.stringValue, !id.isEmpty else {
            throw ACPError.malformed("The response to session/new has no session id.")
        }
        sessions[id] = SessionState()
        return id
    }

    /// `session/prompt`: sends the message and waits for the end of the turn. The updates arrive in `events` meanwhile.
    ///
    /// Cancelling the calling task cancels the turn (`cancel(session:)`) and the call returns `.cancelled` when the
    /// agent confirms it, or after `ACPClientConfiguration.cancelGrace`.
    public func prompt(session sessionID: ACPSessionID, _ blocks: [ACPPromptBlock]) async throws -> ACPStopReason {
        guard initializeResult != nil else { throw ACPError.notInitialized }
        guard let state = sessions[sessionID] else { throw ACPError.unknownSession(sessionID) }
        guard !state.promptActive else { throw ACPError.promptInProgress }
        sessions[sessionID]?.promptActive = true
        sessions[sessionID]?.cancelling = false
        defer { sessions[sessionID]?.promptActive = false }

        let connection = connection
        let params: JSONValue = ["sessionId": .string(sessionID), "prompt": .array(blocks.map(\.json))]
        let request = Task { try await connection.request("session/prompt", params) }
        let grace = configuration.cancelGrace
        let result: JSONValue
        do {
            result = try await withTaskCancellationHandler {
                try await request.value
            } onCancel: {
                Task {
                    await self.cancel(session: sessionID)
                    try? await Task.sleep(for: grace)
                    request.cancel()
                }
            }
        } catch is CancellationError {
            eventSink.yield(.turnEnded(sessionID: sessionID, .cancelled))
            return .cancelled
        } catch {
            // A failed prompt ends the turn too: this marks the end of its updates in the stream, so whoever reads
            // `events` knows it has them all before it reports the failure.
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
        await connection.close()
        await connectionEnded(.disconnected("The connection was closed."))
    }

    /// The hook for changes the agent made with its own tools, outside ACP (docs/08, "Riziko"). The application
    /// passes in what its `VaultWatcher` reports. While a turn is running, changes that are not the result of an
    /// approved proposal of this client become an `ACPEvent.externalChange`; the panel offers to undo them from the
    /// version history. Between turns nothing is reported (the user's own edits are not the agent's).
    public func vaultDidChange(_ changes: [VaultChange]) {
        guard !closed else { return }
        // What an approved write left in a note says "own write" only until the note changes to something else
        // (also between turns): later the same text is a different write, made by someone else.
        for change in changes {
            switch change {
            case .rescan: appliedTexts = [:]
            case .subtreeChanged(let path):
                appliedTexts = appliedTexts.filter { !VaultPath.isDescendant($0.key, of: path) }
            case .changed(let path): if appliedTexts[path] != nil, !isOwnWrite(path) { appliedTexts[path] = nil }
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

    /// The note is what an approved write of this client left in it.
    private func isOwnWrite(_ path: String) -> Bool {
        guard let applied = appliedTexts[path],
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

    fileprivate func handle(notification method: String, params: JSONValue?) {
        switch method {
        case "session/update":
            guard let sessionID = params?["sessionId"]?.stringValue, let update = params?["update"] else {
                eventSink.yield(.diagnostic("A session/update without a session or an update."))
                return
            }
            if sessions[sessionID]?.replaying == true { return }
            let parsed = ACPSessionUpdate(update)
            eventSink.yield(.update(sessionID: sessionID, parsed))
            yieldLimits(of: parsed, update: update, params: params, sessionID: sessionID)
        default:
            // `$/…` notifications and extensions are optional for the receiver.
            if !method.hasPrefix("$/") { eventSink.yield(.diagnostic("Ignored notification \(method).")) }
        }
    }

    /// A window of a subscription may ride on any update (or on the notification); `usage_update` carries its own.
    private func yieldLimits(
        of parsed: ACPSessionUpdate, update: JSONValue, params: JSONValue?, sessionID: ACPSessionID
    ) {
        var windows = AgentLimitWindow.windows(inMeta: params?["_meta"])
        if case .usage = parsed {} else { windows += AgentLimitWindow.windows(inMeta: update["_meta"]) }
        if !windows.isEmpty {
            eventSink.yield(.quota(sessionID: sessionID, AgentQuotaUpdate(windows: windows)))
        }
    }

    private func invalid(_ message: String) -> ACPError {
        .rpc(code: ACPErrorCode.invalidParams, message: message)
    }

    private func knownSession(_ params: JSONValue?) throws -> ACPSessionID {
        guard let id = params?["sessionId"]?.stringValue, sessions[id] != nil else {
            throw invalid("Unknown session.")
        }
        return id
    }

    private func requestPermission(_ params: JSONValue?) async throws -> JSONValue {
        let sessionID = try knownSession(params)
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

    /// The vault-relative path of an absolute path of the agent. Fails closed: relative paths, `.` and `..`, and
    /// everything outside the vault root are refused.
    private func relativePath(_ path: String?) throws -> String {
        guard let path, path.hasPrefix("/") else { throw invalid("The path must be absolute.") }
        let parts = VaultPath.components(path)
        if parts.contains(".") || parts.contains("..") { throw invalid("The path must not contain '.' or '..'.") }
        for root in rootPaths where parts.count > root.count && Array(parts.prefix(root.count)) == root {
            return parts.dropFirst(root.count).joined(separator: "/")
        }
        throw invalid("The path is outside the vault.")
    }

    private static let unavailable = "This path is not available to the agent."

    private func readTextFile(_ params: JSONValue?) throws -> JSONValue {
        let sessionID = try knownSession(params)
        let relative = try relativePath(params?["path"]?.stringValue)
        let startLine = params?["line"].flatMap { $0 == .null ? nil : $0.intValue }
        let limit = params?["limit"].flatMap { $0 == .null ? nil : $0.intValue }
        if let startLine, startLine < 1 { throw invalid("'line' starts at 1.") }
        if let limit, limit < 0 { throw invalid("'limit' must not be negative.") }

        let text: String
        do {
            text = try access.readText(relative, maxBytes: configuration.maxReadBytes)
        } catch let error as ToolError {
            throw ACPError.rpc(code: ACPErrorCode.resourceNotFound, message: error.message)
        }
        eventSink.yield(.noteRead(sessionID: sessionID, path: relative))
        guard startLine != nil || limit != nil else { return ["content": .string(text)] }

        // Swift reads "\r\n" as one character, so a plain split on "\n" would not see the lines of a CRLF note.
        // The slice has "\n" line ends.
        var lines = text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        let endsWithNewline = lines.last == ""
        if endsWithNewline { lines.removeLast() }
        let from = min((startLine ?? 1) - 1, lines.count)
        let to = limit.map { from + min($0, lines.count - from) } ?? lines.count
        let slice = lines[from..<to]
        var content = slice.joined(separator: "\n")
        if !slice.isEmpty, endsWithNewline || to < lines.count { content += "\n" }
        return ["content": .string(content)]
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
        sessions[sessionID]?.proposals.remove(proposal.id)
        switch status {
        case .applied:
            if let written = access.writtenText(relative, maxBytes: configuration.maxReadBytes) {
                appliedTexts[relative] = NoteText.normalized(written)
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

    /// The connection may have ended while a proposal was being made: `connectionEnded` did not know it, so it is
    /// rejected here and the agent gets no success.
    private func rejectIfEnded(_ proposal: EditProposal) async throws {
        await afterProposalCreated?()
        guard closed || Task.isCancelled else { return }
        try? await proposals.reject(id: proposal.id)
        throw ACPError.rpc(code: ACPErrorCode.requestCancelled, message: "Request cancelled")
    }

    // MARK: - Ending

    private func connectionEnded(_ reason: ACPError) async {
        // A second caller waits until the first has rejected the proposals and announced the end.
        guard !closed else {
            await endTask?.value
            return
        }
        closed = true
        let waiting = sessions
        var rejected: [UUID] = []
        for (id, state) in waiting {
            for wait in state.permissions.values {
                wait.resolver.resolve(.cancelled)
                wait.task.cancel()
            }
            rejected.append(contentsOf: state.proposals)
            sessions[id]?.proposals = []
        }
        // The proposals are rejected before the end is announced, so whoever sees `.disconnected` sees them settled.
        let ids = rejected
        let task = Task { [proposals, eventSink] in
            for proposal in ids { try? await proposals.reject(id: proposal) }
            eventSink.yield(.disconnected(reason))
            eventSink.finish()
        }
        endTask = task
        await task.value
    }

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

extension ACPClient {
    /// The blocks of a prompt: the text of the user, the selection as a quote and the current and attached notes as
    /// links to files (`resource_link`, the agent reads them through `fs/read_text_file`). Notes the agent must not
    /// see (locked, ignored, excluded, outside the vault) are left out and returned in `skipped`.
    public nonisolated func promptBlocks(
        text: String, context: AgentContext = AgentContext()
    ) -> (blocks: [ACPPromptBlock], skipped: [String]) {
        var blocks: [ACPPromptBlock] = [.text(text)]
        var skipped: [String] = []
        func usable(_ path: String) -> String? {
            // The plaintext file has to be there: a note locked after its selection was captured has only the locked
            // file left, and the cached text must not reach the agent (the same check as `AgentSession` makes).
            guard let normalized = try? access.normalizedPath(path), access.canUseNow(normalized) else {
                skipped.append(path)
                return nil
            }
            return normalized
        }
        if let selection = context.selection, let path = usable(selection.path) {
            let quote = String(selection.text.prefix(configuration.maxSelectionCharacters))
                .split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
            blocks.append(.text("Selected text from \(path):\n\n\(quote)"))
        }
        var linked = Set<String>()
        let root = access.vault.rootURL.standardizedFileURL
        for path in ([context.currentNote].compactMap { $0 } + context.attachedNotes) {
            guard let normalized = usable(path), linked.insert(normalized).inserted else { continue }
            let url = root.appendingPathComponent(normalized)
            blocks.append(
                configuration.isRemote
                    ? .vaultNote(normalized)
                    : .resourceLink(uri: url.absoluteString, name: url.lastPathComponent, mimeType: "text/markdown"))
        }
        return (blocks, skipped)
    }
}

// MARK: Sessions of the agent

extension ACPClient {
    /// `session/load`: the agent takes up a session it kept (`ACPAgentCapabilities.loadSession`) and answers when it is
    /// loaded. Before that it replays the whole conversation as `session/update` notifications; the client drops them,
    /// because the panel shows the conversation from its own record. Throws `ACPError.unsupported` when the agent
    /// cannot load sessions, and the error of the agent when it does not know this one (the caller starts a new session).
    public func loadSession(_ id: ACPSessionID, mcpServers: [ACPMCPServer] = []) async throws {
        guard let initializeResult else { throw ACPError.notInitialized }
        guard initializeResult.capabilities.loadSession else { throw ACPError.unsupported("session/load") }
        guard sessions[id] == nil else { throw ACPError.malformed("The session is already open.") }
        var parameters = try sessionParameters(mcpServers: mcpServers, capabilities: initializeResult.capabilities)
        parameters["sessionId"] = .string(id)
        var state = SessionState()
        state.replaying = true
        sessions[id] = state
        do {
            // The notifications of the replay are handled before this response (the connection dispatches the
            // messages in the order they came), so the flag is still set for all of them.
            _ = try await connection.request("session/load", .object(parameters))
        } catch {
            sessions[id] = nil
            throw error
        }
        sessions[id]?.replaying = false
    }
}

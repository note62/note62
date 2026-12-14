import Foundation
import Testing
import VaultKit

@testable import AgentKit

/// Two transports joined by two pipes: what one sends, the other reads. No process, no real agent.
func makePipePair() -> (client: PipeTransport, agent: PipeTransport) {
    let toAgent = Pipe()
    let toClient = Pipe()
    let client = PipeTransport(input: toClient.fileHandleForReading, output: toAgent.fileHandleForWriting)
    let agent = PipeTransport(input: toAgent.fileHandleForReading, output: toClient.fileHandleForWriting)
    return (client, agent)
}

func utf8(_ data: Data) -> String {
    String(bytes: data, encoding: .utf8) ?? ""
}

/// Polls until the condition holds (or fails the test after `timeout`).
func eventually(
    timeout: Duration = .seconds(5), _ message: Comment = "condition",
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @Sendable () async -> Bool
) async {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return }
        if Task.isCancelled { return }
        try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("Timed out waiting for \(message)", sourceLocation: sourceLocation)
}

/// An agent simulated in the test process. It speaks ACP over its half of a pipe pair and does what the test script
/// tells it to, one handler call per message of the client.
actor FakeAgent {
    typealias Handler =
        @Sendable (_ agent: FakeAgent, _ method: String, _ id: JSONValue?, _ params: JSONValue) async -> Void

    let transport: PipeTransport
    private var handler: Handler
    private(set) var received: [JSONValue] = []
    private var waiting: [Int: CheckedContinuation<JSONValue, Never>] = [:]
    private var nextID = 1000
    private var readTask: Task<Void, Never>?

    init(transport: PipeTransport, handler: @escaping Handler) {
        self.transport = transport
        self.handler = handler
    }

    func start() {
        let transport = transport
        // Strong on purpose: the test may not keep the agent, and the loop ends when the pipe closes.
        readTask = Task {
            do {
                for try await line in transport.messages { await self.receive(line) }
            } catch {}
        }
    }

    func setHandler(_ handler: @escaping Handler) { self.handler = handler }

    private func receive(_ line: Data) {
        guard let value = JSONValue.parse(line) else { return }
        received.append(value)
        if let method = value["method"]?.stringValue {
            let id = value["id"]
            let params = value["params"] ?? .null
            let handler = handler
            Task { await handler(self, method, id, params) }
        } else if case .some(.int(let id)) = value["id"], let continuation = waiting.removeValue(forKey: id) {
            continuation.resume(returning: value)
        }
    }

    // MARK: Sending

    func send(_ value: JSONValue) async {
        try? await transport.send(Data(value.text.utf8))
    }

    func sendRaw(_ text: String) async {
        try? await transport.send(Data(text.utf8))
    }

    func reply(_ id: JSONValue?, _ result: JSONValue = [:]) async {
        guard let id else { return }
        await send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    func replyError(_ id: JSONValue?, code: Int, _ message: String) async {
        guard let id else { return }
        await send(["jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": .string(message)]])
    }

    func notify(_ method: String, _ params: JSONValue) async {
        await send(["jsonrpc": "2.0", "method": .string(method), "params": params])
    }

    func update(_ session: String, _ update: JSONValue) async {
        await notify("session/update", ["sessionId": .string(session), "update": update])
    }

    func text(_ session: String, _ text: String) async {
        await update(
            session,
            ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": .string(text)]])
    }

    /// A request of the agent to the client; returns the whole response message (`result` or `error`).
    func call(_ method: String, _ params: JSONValue) async -> JSONValue {
        let id = nextID
        nextID += 1
        return await withCheckedContinuation { continuation in
            waiting[id] = continuation
            let message: JSONValue = ["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params]
            Task { await self.send(message) }
        }
    }

    /// The agent exits: its end of the pipes closes.
    func crash() async {
        await transport.close()
    }

    // MARK: Inspecting

    func requests(_ method: String) -> [JSONValue] {
        received.filter { $0["method"]?.stringValue == method }
    }

    func responses() -> [JSONValue] {
        received.filter { $0["method"] == nil }
    }
}

/// The standard answers of an agent to `initialize` and `session/new`; everything else goes to `other`.
func scriptedAgent(
    protocolVersion: Int = 1, mcpHTTP: Bool = true, session: String = "sess-1", loadSession: Bool = false,
    modes: JSONValue? = nil, sessionExtra: [String: JSONValue] = [:], promptImage: Bool = false,
    other: @escaping FakeAgent.Handler = { _, _, _, _ in }
) -> FakeAgent.Handler {
    { agent, method, id, params in
        switch method {
        case "initialize":
            await agent.reply(
                id,
                [
                    "protocolVersion": .int(protocolVersion),
                    "agentCapabilities": [
                        "loadSession": .bool(loadSession), "promptCapabilities": ["image": .bool(promptImage)],
                        "mcpCapabilities": ["http": .bool(mcpHTTP), "sse": false],
                    ],
                    "agentInfo": ["name": "fake-agent", "title": "Fake Agent", "version": "0.1"],
                    "authMethods": [],
                ])
        case "session/new":
            var result: JSONValue = .object(["sessionId": .string(session)].merging(sessionExtra) { $1 })
            if let modes, case .object(var fields) = result {
                fields["modes"] = modes
                result = .object(fields)
            }
            await agent.reply(id, result)
        default:
            await other(agent, method, id, params)
        }
    }
}

/// Collects the events of a client.
actor EventLog {
    private(set) var events: [ACPEvent] = []
    private(set) var statesAtDisconnect: [ProposalStatus?]?
    private var probe: (@Sendable () async -> [ProposalStatus?])?

    init(_ stream: AsyncStream<ACPEvent>) {
        Task { [weak self] in
            for await event in stream { await self?.append(event) }
        }
    }

    /// Takes a snapshot of what `probe` reports at the very moment the `.disconnected` event arrives.
    func snapshotAtDisconnect(_ probe: @escaping @Sendable () async -> [ProposalStatus?]) { self.probe = probe }

    private func append(_ event: ACPEvent) async {
        if case .disconnected = event, let probe { statesAtDisconnect = await probe() }
        events.append(event)
    }

    func updates() -> [ACPSessionUpdate] {
        events.compactMap { if case .update(_, let update) = $0 { update } else { nil } }
    }

    func proposals() -> [EditProposal] {
        events.compactMap { if case .proposalCreated(_, let proposal) = $0 { proposal } else { nil } }
    }

    func externalChanges() -> [ACPExternalChange] {
        events.compactMap { if case .externalChange(let change) = $0 { change } else { nil } }
    }

    func settledChanges() -> [[ACPFileChange]] {
        events.compactMap { if case .changesSettled(let changes) = $0 { changes } else { nil } }
    }

    func noteReads() -> [String] {
        events.compactMap { if case .noteRead(_, let path) = $0 { path } else { nil } }
    }

    func turnEnds() -> [ACPStopReason] {
        events.compactMap { if case .turnEnded(_, let reason) = $0 { reason } else { nil } }
    }

    func diagnostics() -> [String] {
        events.compactMap { if case .diagnostic(let text) = $0 { text } else { nil } }
    }

    func disconnection() -> ACPError? {
        for event in events { if case .disconnected(let error) = event { return error } }
        return nil
    }
}

/// Answers permission requests with a fixed or computed decision and remembers what it was asked.
final class RecordingPermissions: ACPPermissionHandler, @unchecked Sendable {
    private let lock = NSLock()
    private var asked: [ACPPermissionRequest] = []
    private let decision: @Sendable (ACPPermissionRequest) async -> ACPPermissionDecision

    init(_ decision: @escaping @Sendable (ACPPermissionRequest) async -> ACPPermissionDecision) {
        self.decision = decision
    }

    var requests: [ACPPermissionRequest] { lock.withLock { asked } }

    func decide(_ request: ACPPermissionRequest) async -> ACPPermissionDecision {
        lock.withLock { asked.append(request) }
        return await decision(request)
    }

    /// Never answers (the user has not decided yet).
    static var silent: RecordingPermissions {
        RecordingPermissions { _ in
            try? await Task.sleep(for: .seconds(3600))
            return .cancelled
        }
    }
}

/// A vault, a simulated agent and a client connected to it.
struct ACPHarness {
    let env: Env
    let agent: FakeAgent
    let client: ACPClient
    let log: EventLog
    let permissions: RecordingPermissions

    static func make(
        files: [String: String] = [:], excluded: [String] = [],
        permissions: RecordingPermissions = RecordingPermissions { _ in .cancelled },
        cancelGrace: Duration = .seconds(5), mcpHTTP: Bool = true, loadSession: Bool = false,
        maxReadBytes: Int? = nil, allowsWrites: Bool = true, modes: JSONValue? = nil,
        sessionExtra: [String: JSONValue] = [:], isRemote: Bool = false, promptImage: Bool = false,
        other: @escaping FakeAgent.Handler = { _, _, _, _ in },
        configure: (@Sendable (inout ACPClientConfiguration) -> Void)? = nil
    ) async throws -> ACPHarness {
        let env = try await Env(files: files, excluded: excluded)
        let (clientTransport, agentTransport) = makePipePair()
        let agent = FakeAgent(
            transport: agentTransport,
            handler: scriptedAgent(
                mcpHTTP: mcpHTTP, loadSession: loadSession, modes: modes, sessionExtra: sessionExtra,
                promptImage: promptImage, other: other))
        await agent.start()
        var configuration = ACPClientConfiguration()
        configuration.cancelGrace = cancelGrace
        if let maxReadBytes { configuration.maxReadBytes = maxReadBytes }
        configuration.allowsWrites = allowsWrites
        configuration.isRemote = isRemote
        configure?(&configuration)
        let client = ACPClient(
            transport: clientTransport, access: env.configuration.access, proposals: env.proposals,
            permissionHandler: permissions, configuration: configuration)
        let log = EventLog(client.events)
        return ACPHarness(env: env, agent: agent, client: client, log: log, permissions: permissions)
    }

    /// `initialize` and `session/new`.
    func openSession() async throws -> ACPSessionID {
        _ = try await client.initialize()
        return try await client.newSession()
    }

    /// The absolute path of a note of the vault, as the agent sees it.
    func path(_ relative: String) -> String {
        env.vault.rootURL.standardizedFileURL.appendingPathComponent(relative).path
    }
}

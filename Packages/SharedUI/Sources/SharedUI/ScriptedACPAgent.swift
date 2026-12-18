#if DEBUG
import AgentKit
import Foundation

/// An ACP agent played by a script in the process of the app: for tests, previews and screenshots (debug builds
/// only). It speaks the protocol over a pair of pipes and never starts a process or reaches the network.
///
/// Every `session/prompt` plays the next list of steps. The outcome of what the agent asked the client (permission
/// choices, results of writes) is recorded in `outcomes`.
public final class ScriptedACPAgent: @unchecked Sendable {
    public struct PlanEntry: Sendable {
        public let content: String
        public let status: String
        public init(_ content: String, _ status: String) {
            self.content = content
            self.status = status
        }
    }

    /// An option of a permission request (`kind`: `allow_once`, `allow_always`, `reject_once`, `reject_always`).
    public struct Choice: Sendable {
        public let id: String
        public let name: String
        public let kind: String
        public init(_ id: String, _ name: String, _ kind: String) {
            self.id = id
            self.name = name
            self.kind = kind
        }
    }

    /// A `select` option the agent announces (`session/new`) and lets the client change.
    public struct ConfigOption: Sendable {
        public let id: String
        public let name: String
        public let category: String?
        public let values: [(value: String, name: String)]
        public var current: String
        public init(_ id: String, _ name: String, category: String?, values: [(String, String)], current: String) {
            self.id = id
            self.name = name
            self.category = category
            self.values = values.map { (value: $0.0, name: $0.1) }
            self.current = current
        }

        var json: JSONValue {
            var object: [String: JSONValue] = [
                "id": .string(id), "name": .string(name), "type": "select", "currentValue": .string(current),
                "options": .array(values.map { ["value": .string($0.value), "name": .string($0.name)] }),
            ]
            if let category { object["category"] = .string(category) }
            return .object(object)
        }
    }

    /// The older announcement of the models: `models` in the response to `session/new`, set with `session/set_model`
    /// (`knowsSetModel: false`: the agent answers "method not found").
    public struct LegacyModels: Sendable {
        public let models: [(id: String, name: String)]
        public var current: String
        public let knowsSetModel: Bool
        public init(_ models: [(String, String)], current: String, knowsSetModel: Bool = true) {
            self.models = models.map { (id: $0.0, name: $0.1) }
            self.current = current
            self.knowsSetModel = knowsSetModel
        }
    }

    public enum Step: Sendable {
        case text(String)
        case plan([PlanEntry])
        case toolCall(id: String, title: String, kind: String, status: String, rawInput: JSONValue? = nil)
        case toolUpdate(
            id: String, status: String, text: String?, rawOutput: JSONValue? = nil, rawInput: JSONValue? = nil)
        /// Any `session/update` as the agent would send it (a `usage_update`, one with a `_meta`).
        case update(JSONValue)
        /// `session/request_permission`; the choice is recorded as `permission:<option id>` (or `permission:cancelled`).
        case permission(title: String, options: [Choice], kind: String = "edit", rawInput: JSONValue? = nil)
        /// The agent writes a file with its own tools, outside ACP (a path relative to the vault).
        case ownWrite(path: String, content: String)
        /// `fs/write_text_file` with a vault-relative path; waits for the answer and records `write:ok` or
        /// `write:error:<message>`.
        case write(path: String, content: String)
        /// `fs/read_text_file` with a vault-relative path; records `read:ok` or `read:error:<message>`.
        case read(path: String)
        /// A pause between the steps.
        case pause(Duration)
        /// Waits for `session/cancel`, then ends the turn as cancelled.
        case hang
        /// The agent never answers the prompt and ignores `session/cancel`; it is over only when it is terminated.
        case stuck
        /// The agent exits in the middle of the turn (its end of the pipes closes).
        case crash
        /// The prompt fails with an error.
        case fail(code: Int, message: String)
    }

    /// The end of the client: pass it to `ACPClient`.
    public let transport: PipeTransport
    private let agentSide: PipeTransport
    private let lock = NSLock()
    private var prompts: [[Step]]
    private var received: [JSONValue] = []
    private var recorded: [String] = []
    private var waiting: [Int: CheckedContinuation<JSONValue, Never>] = [:]
    private var nextID = 1000
    private var cancelled = false
    private var directory = ""
    private var servers: [JSONValue] = []
    private let modes: JSONValue?
    private let acceptsImages: Bool
    private let agentVersion: String
    private var agentInfo: JSONValue {
        ["name": "scripted-agent", "title": "Scripted Agent", "version": .string(agentVersion)]
    }
    private let loadableSessions: Set<String>?
    private let replay: [String]
    private let loadDelay: Duration
    private let notesBeforeSession: [JSONValue]
    private var configOptions: [ConfigOption]
    private var legacyModels: LegacyModels?
    private var readTask: Task<Void, Never>?

    /// - Parameters:
    ///   - prompts: the steps of each `session/prompt`, in order.
    ///   - modes: the `modes` of the answer to `session/new` (`nil`: the agent has none). A `session/set_mode` is
    ///     recorded as `mode:<id>`.
    ///   - loadableSessions: the sessions `session/load` finds (it is advertised in `initialize`); `nil`: the agent cannot
    ///     load sessions.
    ///   - replay: what the agent replays as answer text before it answers `session/load` (the client drops it).
    ///   - loadDelay: how long `session/load` takes before it answers.
    ///   - agentVersion: the version in `agentInfo` of `initialize`.
    ///   - acceptsImages: the agent announces `promptCapabilities.image`.
    ///   - notesBeforeSession: `session/update` notifications the agent sends before it answers `session/new`, so
    ///     outside any turn (a message of the agent about itself).
    ///   - configOptions: the options of the session (the model, the effort); empty: the agent announces none and does
    ///     not know `session/set_config_option`.
    public init(
        _ prompts: [[Step]], modes: JSONValue? = nil, loadableSessions: Set<String>? = nil, replay: [String] = [],
        loadDelay: Duration = .zero, configOptions: [ConfigOption] = [], legacyModels: LegacyModels? = nil,
        acceptsImages: Bool = false, notesBeforeSession: [JSONValue] = [], agentVersion: String = "0"
    ) {
        self.agentVersion = agentVersion
        self.acceptsImages = acceptsImages
        self.notesBeforeSession = notesBeforeSession
        self.configOptions = configOptions
        self.legacyModels = legacyModels
        self.loadDelay = loadDelay
        self.prompts = prompts
        self.modes = modes
        self.loadableSessions = loadableSessions
        self.replay = replay
        let toAgent = Pipe()
        let toClient = Pipe()
        transport = PipeTransport(input: toClient.fileHandleForReading, output: toAgent.fileHandleForWriting)
        agentSide = PipeTransport(input: toAgent.fileHandleForReading, output: toClient.fileHandleForWriting)
        let agent = agentSide
        readTask = Task { [weak self] in
            do {
                for try await line in agent.messages {
                    guard let self else { return }
                    receive(line)
                }
            } catch {}
        }
    }

    /// The launcher that hands the panel this agent instead of a process.
    public var launcher: ACPAgentLauncher {
        { [self] _, _ in
            ACPLaunchedAgent(
                transport: transport, errorTail: { "The scripted agent stopped." },
                terminate: { [self, agentSide] in
                    lock.withLock { terminations += 1 }
                    await agentSide.close()
                })
        }
    }

    /// How many times the application ended this agent (`ACPLaunchedAgent.terminate`).
    public var terminationCount: Int { lock.withLock { terminations } }
    private var terminations = 0

    /// While `true` the agent receives `session/set_config_option` and never answers it (an agent that hangs).
    public var stallsConfigChanges: Bool {
        get { lock.withLock { stalled } }
        set { lock.withLock { stalled = newValue } }
    }
    private var stalled = false

    /// What the client asked the agent and what the user decided (see `Step`).
    public var outcomes: [String] { lock.withLock { recorded } }
    /// The messages the client sent, in order.
    public var messages: [JSONValue] { lock.withLock { received } }
    /// The `cwd` of `session/new`.
    public var workingDirectory: String { lock.withLock { directory } }
    /// The `mcpServers` of `session/new`.
    public var mcpServers: [JSONValue] { lock.withLock { servers } }

    /// The agent exits at once: its end of the pipes closes.
    public func crash() async { await agentSide.close() }

    // MARK: Messages

    private func receive(_ line: Data) {
        guard let value = JSONValue.parse(line) else { return }
        lock.withLock { received.append(value) }
        guard let method = value["method"]?.stringValue else {
            if case .some(.int(let id)) = value["id"] {
                let continuation = lock.withLock { waiting.removeValue(forKey: id) }
                continuation?.resume(returning: value)
            }
            return
        }
        let id = value["id"]
        let params = value["params"] ?? .null
        switch method {
        case "initialize":
            Task {
                await reply(
                    id,
                    [
                        "protocolVersion": .int(acpProtocolVersion),
                        "agentCapabilities": [
                            "loadSession": .bool(loadableSessions != nil),
                            "promptCapabilities": ["image": .bool(acceptsImages)],
                            "mcpCapabilities": ["http": true, "sse": false],
                        ],
                        "agentInfo": agentInfo,
                        "authMethods": [],
                    ])
            }
        case "session/new":
            lock.withLock {
                directory = params["cwd"]?.stringValue ?? ""
                servers = params["mcpServers"]?.arrayValue ?? []
            }
            Task { await replyNewSession(id) }
        case "session/set_mode":
            record("mode:\(params["modeId"]?.stringValue ?? "")")
            Task { await reply(id, [:]) }
        case "session/load":
            let known = loadableSessions?.contains(params["sessionId"]?.stringValue ?? "") ?? false
            lock.withLock { recorded.append("load:" + (params["sessionId"]?.stringValue ?? "")) }
            Task {
                guard known else {
                    await replyError(id, code: -32002, "Session not found")
                    return
                }
                for text in replay {
                    await send(
                        [
                            "jsonrpc": "2.0", "method": "session/update",
                            "params": [
                                "sessionId": params["sessionId"] ?? "scripted-1",
                                "update": [
                                    "sessionUpdate": "agent_message_chunk",
                                    "content": ["type": "text", "text": .string(text)],
                                ],
                            ],
                        ])
                }
                if loadDelay > .zero { try? await Task.sleep(for: loadDelay) }
                await reply(id, .null)
            }
        case "session/set_config_option" where !lock.withLock({ configOptions.isEmpty }):
            Task { await replySetConfig(id, params) }
        case "session/set_model" where lock.withLock({ legacyModels?.knowsSetModel == true }):
            let model = params["modelId"]?.stringValue ?? ""
            lock.withLock {
                legacyModels?.current = model
                recorded.append("model:\(model)")
            }
            Task { await reply(id, [:]) }
        case "session/prompt":
            let steps: [Step] = lock.withLock {
                cancelled = false
                return prompts.isEmpty ? [] : prompts.removeFirst()
            }
            Task { await play(steps, id: id) }
        case "session/cancel":
            lock.withLock { cancelled = true }
        default:
            Task { await replyError(id, code: -32601, "Method not found: \(method)") }
        }
    }

    private func replyNewSession(_ id: JSONValue?) async {
        for note in notesBeforeSession { await update(note) }
        let options = lock.withLock { configOptions }
        var result: [String: JSONValue] = ["sessionId": "scripted-1"]
        if let modes { result["modes"] = modes }
        if !options.isEmpty { result["configOptions"] = .array(options.map(\.json)) }
        if let legacy = lock.withLock({ legacyModels }) {
            result["models"] = [
                "currentModelId": .string(legacy.current),
                "availableModels": .array(legacy.models.map { ["modelId": .string($0.id), "name": .string($0.name)] }),
            ]
        }
        await reply(id, .object(result))
    }

    /// `session/set_config_option`: takes the value and answers with the whole list.
    private func replySetConfig(_ id: JSONValue?, _ params: JSONValue) async {
        if lock.withLock({ stalled }) {
            record("config-stalled")
            return
        }
        let target = params["configId"]?.stringValue
        let value = params["value"]?.stringValue ?? ""
        let list: [ConfigOption] = lock.withLock {
            if let index = configOptions.firstIndex(where: { $0.id == target }) {
                configOptions[index].current = value
                recorded.append("config:\(configOptions[index].id)=\(value)")
            }
            return configOptions
        }
        await reply(id, ["configOptions": .array(list.map(\.json))])
    }

    private func send(_ value: JSONValue) async {
        try? await agentSide.send(Data(value.text.utf8))
    }

    private func reply(_ id: JSONValue?, _ result: JSONValue) async {
        guard let id else { return }
        await send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private func replyError(_ id: JSONValue?, code: Int, _ message: String) async {
        guard let id else { return }
        await send(["jsonrpc": "2.0", "id": id, "error": ["code": .int(code), "message": .string(message)]])
    }

    private func update(_ update: JSONValue) async {
        await send(
            [
                "jsonrpc": "2.0", "method": "session/update",
                "params": ["sessionId": "scripted-1", "update": update],
            ])
    }

    /// A request to the client; returns the whole response message.
    private func call(_ method: String, _ params: JSONValue) async -> JSONValue {
        let id = lock.withLock {
            nextID += 1
            return nextID
        }
        return await withCheckedContinuation { continuation in
            lock.withLock { waiting[id] = continuation }
            Task {
                await send(["jsonrpc": "2.0", "id": .int(id), "method": .string(method), "params": params])
            }
        }
    }

    private func record(_ text: String) { lock.withLock { recorded.append(text) } }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    // MARK: Script

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func play(_ steps: [Step], id: JSONValue?) async {
        for step in steps {
            switch step {
            case .text(let text):
                await update([
                    "sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": .string(text)],
                ])
            case .plan(let entries):
                await update(
                    [
                        "sessionUpdate": "plan",
                        "entries": .array(
                            entries.map {
                                ["content": .string($0.content), "priority": "medium", "status": .string($0.status)]
                            }),
                    ])
            case .toolCall(let toolID, let title, let kind, let status, let rawInput):
                var fields: [String: JSONValue] = [
                    "sessionUpdate": "tool_call", "toolCallId": .string(toolID), "title": .string(title),
                    "kind": .string(kind), "status": .string(status),
                ]
                if let rawInput { fields["rawInput"] = rawInput }
                await update(.object(fields))
            case .toolUpdate(let toolID, let status, let text, let rawOutput, let rawInput):
                var update: [String: JSONValue] = [
                    "sessionUpdate": "tool_call_update", "toolCallId": .string(toolID), "status": .string(status),
                ]
                if let text {
                    update["content"] = [["type": "content", "content": ["type": "text", "text": .string(text)]]]
                }
                if let rawOutput { update["rawOutput"] = rawOutput }
                if let rawInput { update["rawInput"] = rawInput }
                await self.update(.object(update))
            case .update(let value):
                await update(value)
            case .permission(let title, let options, let kind, let rawInput):
                var toolCall: JSONValue = [
                    "toolCallId": "permission-1", "title": .string(title), "kind": .string(kind),
                ]
                if let rawInput, case .object(var fields) = toolCall {
                    fields["rawInput"] = rawInput
                    toolCall = .object(fields)
                }
                let response = await call(
                    "session/request_permission",
                    [
                        "sessionId": "scripted-1",
                        "toolCall": toolCall,
                        "options": .array(
                            options.map {
                                ["optionId": .string($0.id), "name": .string($0.name), "kind": .string($0.kind)]
                            }),
                    ])
                let outcome = response["result"]?["outcome"]
                if outcome?["outcome"]?.stringValue == "selected", let option = outcome?["optionId"]?.stringValue {
                    record("permission:\(option)")
                } else {
                    record("permission:cancelled")
                }
            case .write(let path, let content):
                let absolute = workingDirectory + "/" + path
                let response = await call(
                    "fs/write_text_file",
                    ["sessionId": "scripted-1", "path": .string(absolute), "content": .string(content)])
                if let message = response["error"]?["message"]?.stringValue {
                    record("write:error:\(message)")
                } else {
                    record("write:ok")
                }
            case .ownWrite(let path, let content):
                let url = URL(fileURLWithPath: workingDirectory).appendingPathComponent(path)
                try? FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? Data(content.utf8).write(to: url)
            case .read(let path):
                let absolute = workingDirectory + "/" + path
                let response = await call(
                    "fs/read_text_file", ["sessionId": "scripted-1", "path": .string(absolute)])
                if let message = response["error"]?["message"]?.stringValue {
                    record("read:error:\(message)")
                } else {
                    record("read:ok")
                }
            case .pause(let duration):
                try? await Task.sleep(for: duration)
            case .hang:
                while !isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            case .stuck:
                while terminationCount == 0, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
                return
            case .crash:
                await agentSide.close()
                return
            case .fail(let code, let message):
                await replyError(id, code: code, message)
                return
            }
        }
        await reply(id, ["stopReason": isCancelled ? "cancelled" : "end_turn"])
    }
}
#endif

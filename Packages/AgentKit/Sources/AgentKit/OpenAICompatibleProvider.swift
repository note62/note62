import Foundation

/// Settings of a provider that speaks the OpenAI Chat Completions protocol: OpenAI itself and Ollama (or any other
/// OpenAI-compatible server). The model is a setting, not a part of the logic.
public struct OpenAICompatibleConfiguration: Sendable, Equatable {
    /// Stable identifier of the provider, for settings and history ("openai", "ollama").
    public var id: String
    public var model: String
    public var baseURL: URL
    /// Path of the chat endpoint relative to `baseURL`.
    public var chatPath: String
    /// Account name of the API key in the `SecretStore`.
    public var apiKeyAccount: String
    /// Without a key (Ollama) the request goes out without the `Authorization` header.
    public var requiresAPIKey: Bool
    /// Headers besides the authorization (they must not contain secrets).
    public var extraHeaders: [String: String]
    /// Name of the field that limits the output (`max_completion_tokens` for OpenAI, `max_tokens` for the rest).
    public var maxTokensField: String
    public var retry: RetryPolicy
    /// `reasoning_effort` (low, medium or high); `nil` leaves it to the model.
    public var effort: AgentEffort?

    public init(
        id: String, model: String, baseURL: URL, chatPath: String = "v1/chat/completions",
        apiKeyAccount: String, requiresAPIKey: Bool = true, extraHeaders: [String: String] = [:],
        maxTokensField: String = "max_tokens", retry: RetryPolicy = RetryPolicy(), effort: AgentEffort? = nil
    ) {
        self.effort = effort
        self.id = id
        self.model = model
        self.baseURL = baseURL
        self.chatPath = chatPath
        self.apiKeyAccount = apiKeyAccount
        self.requiresAPIKey = requiresAPIKey
        self.extraHeaders = extraHeaders
        self.maxTokensField = maxTokensField
        self.retry = retry
    }

    /// OpenAI (`api.openai.com`).
    public static func openAI(
        model: String = ProviderKind.openAI.defaultModel, baseURL: URL = ProviderKind.openAI.defaultBaseURL,
        retry: RetryPolicy = RetryPolicy(), effort: AgentEffort? = nil
    ) -> OpenAICompatibleConfiguration {
        OpenAICompatibleConfiguration(
            id: ProviderKind.openAI.rawValue, model: model, baseURL: baseURL,
            apiKeyAccount: ProviderKind.openAI.apiKeyAccount, maxTokensField: "max_completion_tokens", retry: retry,
            effort: effort)
    }

    /// Ollama on this machine. The key is optional (a remote Ollama behind a proxy may want one); plain HTTP is
    /// accepted for loopback addresses only.
    public static func ollama(
        model: String = ProviderKind.ollama.defaultModel, baseURL: URL = ProviderKind.ollama.defaultBaseURL,
        retry: RetryPolicy = RetryPolicy()
    ) -> OpenAICompatibleConfiguration {
        OpenAICompatibleConfiguration(
            id: ProviderKind.ollama.rawValue, model: model, baseURL: baseURL,
            apiKeyAccount: ProviderKind.ollama.apiKeyAccount, requiresAPIKey: false, retry: retry)
    }
}

/// OpenAI Chat Completions with streaming and function calling (`POST <base>/<chatPath>`, server-sent events).
public struct OpenAICompatibleProvider: AgentProvider {
    public var id: String { configuration.id }
    public let configuration: OpenAICompatibleConfiguration
    private let secrets: any SecretStore
    private let transport: any HTTPTransport
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    /// - Parameter sleep: waits between attempts; tests replace it so they do not wait.
    public init(
        configuration: OpenAICompatibleConfiguration, secrets: any SecretStore,
        transport: any HTTPTransport = URLSessionTransport(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = defaultProviderSleep
    ) {
        self.configuration = configuration
        self.secrets = secrets
        self.transport = transport
        self.sleep = sleep
    }

    public func respond(to request: ProviderRequest) -> AsyncThrowingStream<ProviderEvent, any Error> {
        providerStream { continuation in
            let (http, key) = try await httpRequest(for: request)
            let exchange = StreamingExchange(transport: transport, retry: configuration.retry, sleep: sleep)
            try await exchange.run(
                http, redact: key, makeAssembler: { OpenAIStreamAssembler() },
                deliver: { continuation.yield($0) })
        }
    }

    private func httpRequest(for request: ProviderRequest) async throws -> (HTTPRequest, String?) {
        try ProviderEndpoint.validate(configuration.baseURL)
        let key = try await ProviderKey.load(from: secrets, account: configuration.apiKeyAccount)
        if configuration.requiresAPIKey && key == nil { throw AgentError.missingAPIKey }

        guard let data = try? JSONEncoder().encode(Self.body(for: request, configuration: configuration)) else {
            throw AgentError.malformedResponse("The request could not be encoded.")
        }
        var headers = configuration.extraHeaders
        headers["content-type"] = "application/json"
        headers["accept"] = "text/event-stream"
        if let key { headers["authorization"] = "Bearer \(key)" }
        return (
            HTTPRequest(
                url: ProviderEndpoint.url(configuration.baseURL, path: configuration.chatPath), headers: headers,
                body: data), key
        )
    }

    static func body(for request: ProviderRequest, configuration: OpenAICompatibleConfiguration) -> JSONValue {
        var messages: [JSONValue] = []
        if !request.system.isEmpty { messages.append(["role": "system", "content": .string(request.system)]) }
        for message in request.messages { messages.append(contentsOf: wire(message)) }
        var object: [String: JSONValue] = [
            "model": .string(configuration.model), "stream": true, "messages": .array(messages),
            "stream_options": ["include_usage": true],
            configuration.maxTokensField: .int(request.maxOutputTokens + reasoningReserve(configuration.effort)),
        ]
        if let effort = configuration.effort { object["reasoning_effort"] = .string(effort.rawValue) }
        if !request.tools.isEmpty {
            object["tools"] = .array(
                request.tools.map {
                    [
                        "type": "function",
                        "function": [
                            "name": .string($0.name), "description": .string($0.description),
                            "parameters": $0.inputSchema,
                        ],
                    ]
                })
        }
        return .object(object)
    }

    /// The tokens added to the output limit for a model that reasons: its reasoning tokens count against the limit, so
    /// without the reserve a high level could use all of it and leave no answer (`finish_reason: length`).
    private static func reasoningReserve(_ effort: AgentEffort?) -> Int {
        effort.map(ProviderKind.geminiThinkingBudget) ?? 0
    }

    /// One conversation message as one or more Chat Completions messages: tool results are messages of their own
    /// (role `tool`), and they must directly follow the assistant message with the calls.
    private static func wire(_ message: AgentMessage) -> [JSONValue] {
        switch message.role {
        case .assistant:
            var object: [String: JSONValue] = ["role": "assistant"]
            let text = message.text
            object["content"] = text.isEmpty ? .null : .string(text)
            let calls = message.toolUses
            if !calls.isEmpty {
                object["tool_calls"] = .array(
                    calls.map {
                        [
                            "id": .string($0.id), "type": "function",
                            "function": ["name": .string($0.name), "arguments": .string($0.input.text)],
                        ]
                    })
            }
            return [.object(object)]
        case .user:
            var output: [JSONValue] = []
            for block in message.content {
                if case .toolResult(let id, let content, let isError) = block {
                    output.append([
                        "role": "tool", "tool_call_id": .string(id),
                        "content": .string(isError ? "Error: \(content)" : content),
                    ])
                }
            }
            let text = message.text
            if !text.isEmpty { output.append(["role": "user", "content": .string(text)]) }
            return output
        }
    }
}

/// Turns the chunks of a Chat Completions stream into `ProviderEvent`s and collects the whole message.
struct OpenAIStreamAssembler: StreamAssembling {
    private struct PendingCall {
        var id: String
        var name = ""
        var arguments = ""
        var started = false
    }

    private var text = ""
    private var calls: [Int: PendingCall] = [:]
    private var finishReason: String?
    private var usage = TokenUsage()
    private var isComplete = false
    private var refused = false

    mutating func handle(_ event: SSEEvent, redact key: String?) throws -> [ProviderEvent] {
        let payload = event.data.trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" { return try complete() }
        guard !isComplete else { return [] }
        guard let json = JSONValue.parse(Data(payload.utf8)), json.objectValue != nil else {
            throw AgentError.malformedResponse("An event is not valid JSON.")
        }
        if let error = json["error"], error != .null { throw ProviderErrors.streamError(error, redact: key) }
        if let payload = json["usage"], payload != .null { merge(payload) }

        var output: [ProviderEvent] = []
        guard let choice = json["choices"]?.arrayValue?.first else { return output }
        if let reason = choice["finish_reason"]?.stringValue { finishReason = reason }
        guard let delta = choice["delta"] else { return output }
        if let piece = delta["content"]?.stringValue, !piece.isEmpty {
            text += piece
            output.append(.textDelta(piece))
        }
        // A refusal of the model streams as `delta.refusal`; it is shown as the text of the answer.
        if let piece = delta["refusal"]?.stringValue, !piece.isEmpty {
            refused = true
            text += piece
            output.append(.textDelta(piece))
        }
        for (offset, call) in (delta["tool_calls"]?.arrayValue ?? []).enumerated() {
            if let started = apply(toolCall: call, offset: offset) { output.append(started) }
        }
        return output
    }

    /// Adds a piece of a tool call; returns the start event when the call becomes known.
    private mutating func apply(toolCall call: JSONValue, offset: Int) -> ProviderEvent? {
        let index = call["index"]?.intValue ?? offset
        var pending = calls[index] ?? PendingCall(id: "")
        if let id = call["id"]?.stringValue, !id.isEmpty { pending.id = id }
        let function = call["function"]
        if let name = function?["name"]?.stringValue, !name.isEmpty { pending.name = name }
        switch function?["arguments"] {
        case .string(let piece)?: pending.arguments += piece
        case .object(let object)?: pending.arguments = JSONValue.object(object).text  // Ollama, whole at once
        default: break
        }
        var started: ProviderEvent?
        if !pending.started, !pending.name.isEmpty {
            if pending.id.isEmpty { pending.id = "call_\(index)_\(UUID().uuidString.prefix(8))" }
            pending.started = true
            started = .toolUseStarted(id: pending.id, name: pending.name)
        }
        calls[index] = pending
        return started
    }

    /// A server that closes the stream after the finish reason without `[DONE]` is accepted; any other early end is
    /// a broken stream.
    mutating func finish() throws -> [ProviderEvent] {
        if isComplete { return [] }
        guard finishReason != nil else {
            throw AgentError.malformedResponse("The stream ended before the message was complete.")
        }
        return try complete()
    }

    private mutating func merge(_ payload: JSONValue) {
        let prompt = payload["prompt_tokens"]?.intValue ?? 0
        let cached = payload["prompt_tokens_details"]?["cached_tokens"]?.intValue ?? 0
        usage.inputTokens = max(0, prompt - cached)
        usage.cacheReadInputTokens = cached
        usage.outputTokens = payload["completion_tokens"]?.intValue ?? usage.outputTokens
    }

    private mutating func complete() throws -> [ProviderEvent] {
        guard !isComplete else { return [] }
        guard let finishReason else {
            throw AgentError.malformedResponse("The message has no finish reason.")
        }
        var content: [ContentBlock] = []
        if !text.isEmpty { content.append(.text(text)) }
        for index in calls.keys.sorted() {
            guard let call = calls[index] else { continue }
            guard !call.name.isEmpty else { throw AgentError.malformedResponse("A tool call has no name.") }
            let source = call.arguments.trimmingCharacters(in: .whitespaces).isEmpty ? "{}" : call.arguments
            guard let input = JSONValue.parse(Data(source.utf8)), input.objectValue != nil else {
                throw AgentError.malformedResponse("The arguments of tool '\(call.name)' are not a JSON object.")
            }
            content.append(.toolUse(id: call.id, name: call.name, input: input))
        }
        let hasCalls = content.contains { if case .toolUse = $0 { true } else { false } }
        let stop: StopReason
        switch finishReason {
        // Some servers (Ollama) finish a message with calls as "stop".
        case "stop": stop = hasCalls ? .toolUse : .endTurn
        case "tool_calls", "function_call": stop = .toolUse
        case "length": stop = .maxTokens
        case "content_filter": stop = .refusal
        default: stop = .other(finishReason)
        }
        isComplete = true
        return [
            .completed(
                ProviderResponse(
                    message: AgentMessage(role: .assistant, content: content), stopReason: refused ? .refusal : stop,
                    usage: usage))
        ]
    }
}

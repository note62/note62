import Foundation

/// Settings of the Gemini provider (Google AI Studio API with an API key).
public struct GeminiConfiguration: Sendable, Equatable {
    public var model: String
    public var baseURL: URL
    /// Account name of the API key in the `SecretStore`.
    public var apiKeyAccount: String
    public var retry: RetryPolicy
    /// The thinking budget of the model (`thinkingConfig.thinkingBudget`); `nil` leaves it to the model.
    public var effort: AgentEffort?

    public init(
        model: String = ProviderKind.gemini.defaultModel, baseURL: URL = ProviderKind.gemini.defaultBaseURL,
        apiKeyAccount: String = ProviderKind.gemini.apiKeyAccount, retry: RetryPolicy = RetryPolicy(),
        effort: AgentEffort? = nil
    ) {
        self.model = model
        self.baseURL = baseURL
        self.apiKeyAccount = apiKeyAccount
        self.retry = retry
        self.effort = effort
    }
}

/// Gemini `streamGenerateContent` (server-sent events) with function calling. The key travels in the
/// `x-goog-api-key` header, never in the URL.
public struct GeminiProvider: AgentProvider {
    public let id = ProviderKind.gemini.rawValue
    public let configuration: GeminiConfiguration
    private let secrets: any SecretStore
    private let transport: any HTTPTransport
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let signatures = GeminiSignatures.shared

    /// - Parameter sleep: waits between attempts; tests replace it so they do not wait.
    public init(
        configuration: GeminiConfiguration = GeminiConfiguration(), secrets: any SecretStore,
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
                http, redact: key, makeAssembler: { GeminiStreamAssembler(signatures: signatures) },
                deliver: { continuation.yield($0) })
        }
    }

    private func httpRequest(for request: ProviderRequest) async throws -> (HTTPRequest, String) {
        try ProviderEndpoint.validate(configuration.baseURL)
        // The model ID becomes a path segment: no way out of it.
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        guard !configuration.model.isEmpty, configuration.model.unicodeScalars.allSatisfy(allowed.contains) else {
            throw AgentError.malformedResponse("The model ID is not valid.")
        }
        guard let key = try await ProviderKey.load(from: secrets, account: configuration.apiKeyAccount) else {
            throw AgentError.missingAPIKey
        }
        guard
            let data = try? JSONEncoder().encode(
                Self.body(for: request, signatures: signatures, effort: configuration.effort)),
            var components = URLComponents(
                url: ProviderEndpoint.url(configuration.baseURL, path: "v1beta/models"), resolvingAgainstBaseURL: false)
        else { throw AgentError.malformedResponse("The request could not be encoded.") }
        components.path += "/\(configuration.model):streamGenerateContent"
        components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        guard let url = components.url else { throw AgentError.insecureEndpoint }
        return (
            HTTPRequest(
                url: url,
                headers: [
                    "x-goog-api-key": key, "content-type": "application/json", "accept": "text/event-stream",
                ], body: data), key
        )
    }

    static func body(
        for request: ProviderRequest, signatures: GeminiSignatures, effort: AgentEffort? = nil
    ) -> JSONValue {
        // A function response carries the name of the function, which the conversation has only on the call.
        var names: [String: String] = [:]
        for message in request.messages {
            for call in message.toolUses { names[call.id] = call.name }
        }
        signatures.protect(activeTurnCallIDs(request.messages))
        var object: [String: JSONValue] = [
            "contents": .array(request.messages.compactMap { wire($0, names: names, signatures: signatures) }),
            "generationConfig": ["maxOutputTokens": .int(request.maxOutputTokens)],
        ]
        if let effort {
            // The output limit includes the thinking tokens: the budget is added to it, so the answer keeps its room.
            let budget = ProviderKind.geminiThinkingBudget(effort)
            object["generationConfig"] = [
                "maxOutputTokens": .int(request.maxOutputTokens + budget),
                "thinkingConfig": ["thinkingBudget": .int(budget)],
            ]
        }
        if !request.system.isEmpty {
            object["systemInstruction"] = ["parts": [["text": .string(request.system)]]]
        }
        if !request.tools.isEmpty {
            object["tools"] = [
                [
                    "functionDeclarations": .array(
                        request.tools.map {
                            [
                                "name": .string($0.name), "description": .string($0.description),
                                "parametersJsonSchema": $0.inputSchema,
                            ]
                        })
                ]
            ]
        }
        return .object(object)
    }

    /// The IDs of the calls in the active turn: everything after the last message that carries user text (a message
    /// with only tool results continues the turn). Gemini 3 rejects these calls without their signature.
    static func activeTurnCallIDs(_ messages: [AgentMessage]) -> Set<String> {
        let start = messages.lastIndex { $0.role == .user && !$0.text.isEmpty }.map { $0 + 1 } ?? 0
        return Set(messages[start...].flatMap { $0.toolUses.map(\.id) })
    }

    private static func wire(
        _ message: AgentMessage, names: [String: String], signatures: GeminiSignatures
    ) -> JSONValue? {
        var parts: [JSONValue] = []
        switch message.role {
        case .assistant:
            let text = message.text
            if !text.isEmpty { parts.append(["text": .string(text)]) }
            for call in message.toolUses {
                var part: [String: JSONValue] = [
                    "functionCall": ["name": .string(call.name), "args": call.input]
                ]
                if let signature = signatures.signature(for: call.id) { part["thoughtSignature"] = .string(signature) }
                parts.append(.object(part))
            }
        case .user:
            for block in message.content {
                if case .toolResult(let id, let content, let isError) = block {
                    parts.append([
                        "functionResponse": [
                            "name": .string(names[id] ?? "unknown"),
                            "response": [(isError ? "error" : "output"): .string(content)],
                        ]
                    ])
                }
            }
            let text = message.text
            if !text.isEmpty { parts.append(["text": .string(text)]) }
        }
        guard !parts.isEmpty else { return nil }
        return ["role": message.role == .assistant ? "model" : "user", "parts": .array(parts)]
    }
}

/// Gemini 3 asks for the `thoughtSignature` of a function call to be sent back with it. The conversation model has
/// no room for it, so the provider remembers the signatures of the calls it has received (by call ID).
///
/// The memory is bounded, but the signatures of the calls of an active turn (``protect(_:)``, set from every request
/// that is built) are evicted last: only the unprotected ones go over the soft limit, so a long turn or other
/// conversations cannot push out what the turn still needs. A hard limit keeps the memory bounded regardless.
final class GeminiSignatures: @unchecked Sendable {
    static let shared = GeminiSignatures()

    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var order: [String] = []
    private var protected: Set<String> = []
    private let limit: Int
    private let hardLimit: Int

    init(limit: Int = 256, hardLimit: Int = 4096) {
        self.limit = limit
        self.hardLimit = hardLimit
    }

    func signature(for id: String) -> String? { lock.withLock { values[id] } }

    /// Marks the calls of the active turn: they stay while their turn is running (until the hard limit).
    func protect(_ ids: Set<String>) {
        lock.withLock { protected.formUnion(ids) }
    }

    func remember(_ signature: String, for id: String) {
        lock.withLock {
            if values.updateValue(signature, forKey: id) == nil { order.append(id) }
            // Over the soft limit the oldest unprotected signature goes first.
            while order.count > limit, let index = order.firstIndex(where: { !protected.contains($0) && $0 != id }) {
                values[order.remove(at: index)] = nil
            }
            while order.count > hardLimit { values[order.removeFirst()] = nil }
            protected.formIntersection(values.keys)
        }
    }
}

/// Turns the chunks of a `streamGenerateContent` stream into `ProviderEvent`s and collects the whole message.
struct GeminiStreamAssembler: StreamAssembling {
    let signatures: GeminiSignatures
    private var text = ""
    private var calls: [ToolCall] = []
    private var finishReason: String?
    private var blocked = false
    private var usage = TokenUsage()

    init(signatures: GeminiSignatures) {
        self.signatures = signatures
    }

    mutating func handle(_ event: SSEEvent, redact key: String?) throws -> [ProviderEvent] {
        guard let json = JSONValue.parse(Data(event.data.utf8)), json.objectValue != nil else {
            throw AgentError.malformedResponse("An event is not valid JSON.")
        }
        if let error = json["error"], error != .null { throw ProviderErrors.streamError(error, redact: key) }
        if let metadata = json["usageMetadata"] { merge(metadata) }
        if json["promptFeedback"]?["blockReason"]?.stringValue != nil { blocked = true }

        var output: [ProviderEvent] = []
        guard let candidate = json["candidates"]?.arrayValue?.first else { return output }
        if let reason = candidate["finishReason"]?.stringValue { finishReason = reason }
        for part in candidate["content"]?["parts"]?.arrayValue ?? [] {
            if part["thought"]?.boolValue == true { continue }  // thought summaries are not part of the answer
            if let piece = part["text"]?.stringValue, !piece.isEmpty {
                text += piece
                output.append(.textDelta(piece))
            } else if let call = part["functionCall"], let name = call["name"]?.stringValue, !name.isEmpty {
                let args = call["args"] ?? .object([:])
                guard args.objectValue != nil else {
                    throw AgentError.malformedResponse("The arguments of tool '\(name)' are not a JSON object.")
                }
                let id = "call_\(calls.count)_\(UUID().uuidString.prefix(8))"
                if let signature = part["thoughtSignature"]?.stringValue { signatures.remember(signature, for: id) }
                calls.append(ToolCall(id: id, name: name, input: args))
                output.append(.toolUseStarted(id: id, name: name))
            }
        }
        return output
    }

    /// Gemini has no end marker: the stream is complete when a finish reason (or a block of the prompt) came.
    mutating func finish() throws -> [ProviderEvent] {
        guard finishReason != nil || blocked else {
            throw AgentError.malformedResponse("The stream ended before the message was complete.")
        }
        var content: [ContentBlock] = []
        if !text.isEmpty { content.append(.text(text)) }
        for call in calls { content.append(.toolUse(id: call.id, name: call.name, input: call.input)) }
        let stop: StopReason
        switch finishReason {
        case _ where !calls.isEmpty: stop = .toolUse
        case nil: stop = .refusal  // the prompt was blocked
        case "STOP": stop = .endTurn
        case "MAX_TOKENS": stop = .maxTokens
        case "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII", "IMAGE_SAFETY", "LANGUAGE":
            stop = .refusal
        case .some(let reason): stop = .other(reason)
        }
        return [
            .completed(
                ProviderResponse(
                    message: AgentMessage(role: .assistant, content: content), stopReason: stop, usage: usage))
        ]
    }

    private mutating func merge(_ metadata: JSONValue) {
        let prompt = metadata["promptTokenCount"]?.intValue ?? 0
        let cached = metadata["cachedContentTokenCount"]?.intValue ?? 0
        usage.inputTokens = max(0, prompt - cached)
        usage.cacheReadInputTokens = cached
        usage.outputTokens =
            (metadata["candidatesTokenCount"]?.intValue ?? 0) + (metadata["thoughtsTokenCount"]?.intValue ?? 0)
    }
}

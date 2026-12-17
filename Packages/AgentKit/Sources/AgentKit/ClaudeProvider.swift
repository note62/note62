import Foundation

/// How a failed request is repeated: rate limit (429), overload (529), server errors and lost connections, but only
/// while nothing of the answer has been delivered yet. The pause follows `retry-after` when the API sends it.
public struct RetryPolicy: Sendable, Equatable {
    /// Attempts in total (1 means no retry).
    public var maxAttempts = 3
    public var baseDelay: TimeInterval = 1
    public var maxDelay: TimeInterval = 30

    public init(maxAttempts: Int = 3, baseDelay: TimeInterval = 1, maxDelay: TimeInterval = 30) {
        self.maxAttempts = maxAttempts
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
    }

    func delay(afterAttempt attempt: Int, retryAfter: TimeInterval?) -> TimeInterval {
        let exponential = baseDelay * pow(2, Double(attempt - 1))
        return min(maxDelay, max(retryAfter ?? 0, exponential))
    }
}

/// Settings of the Claude provider. The model is a setting, not a part of the logic.
public struct ClaudeConfiguration: Sendable, Equatable {
    /// Model ID (docs/08: the newest Sonnet by default, changed in the settings).
    public var model: String
    public var baseURL: URL
    public var apiVersion: String
    /// Account name of the API key in the `SecretStore`.
    public var apiKeyAccount: String
    public var retry: RetryPolicy
    /// `output_config.effort`; `nil` leaves it to the API.
    public var effort: AgentEffort?

    public static let defaultModel = "claude-sonnet-5-5"
    /// The models the settings offer (the user may also type another ID).
    public static let knownModels = ["claude-sonnet-5-5", "claude-opus-5-5", "claude-haiku-5-5", "claude-fable-5-2"]

    public init(
        model: String = ClaudeConfiguration.defaultModel,
        baseURL: URL = URL(string: "https://api.anthropic.com")!,
        apiVersion: String = "2023-06-01",
        apiKeyAccount: String = "anthropic-api-key",
        retry: RetryPolicy = RetryPolicy(), effort: AgentEffort? = nil
    ) {
        self.model = model
        self.baseURL = baseURL
        self.apiVersion = apiVersion
        self.apiKeyAccount = apiKeyAccount
        self.retry = retry
        self.effort = effort
    }
}

/// Anthropic Messages API with streaming (`POST /v1/messages`, server-sent events).
public struct ClaudeProvider: AgentProvider {
    public let id = "anthropic"
    /// Images and PDF files go as `image` and `document` blocks.
    public var acceptsBinaryAttachments: Bool { true }
    public let configuration: ClaudeConfiguration
    private let secrets: any SecretStore
    private let transport: any HTTPTransport
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    /// - Parameter sleep: waits between attempts; tests replace it so they do not wait.
    public init(
        configuration: ClaudeConfiguration = ClaudeConfiguration(), secrets: any SecretStore,
        transport: any HTTPTransport = URLSessionTransport(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        self.configuration = configuration
        self.secrets = secrets
        self.transport = transport
        self.sleep = sleep
    }

    public func respond(to request: ProviderRequest) -> AsyncThrowingStream<ProviderEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await run(request, continuation)
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: AgentError.cancelled)
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Attempts

    private func run(
        _ request: ProviderRequest, _ continuation: AsyncThrowingStream<ProviderEvent, any Error>.Continuation
    ) async throws {
        let http = try await httpRequest(for: request)
        var attempt = 1
        while true {
            try Task.checkCancellation()
            var delivered = false
            do {
                try await attemptOnce(http, redact: http.headers["x-api-key"]) { event in
                    delivered = true
                    continuation.yield(event)
                }
                return
            } catch let error as AgentError where error.isRetryable && !delivered {
                guard attempt < configuration.retry.maxAttempts else { throw error }
                try await sleep(configuration.retry.delay(afterAttempt: attempt, retryAfter: error.retryAfter))
                attempt += 1
            }
        }
    }

    private func attemptOnce(
        _ http: HTTPRequest, redact key: String?, deliver: (ProviderEvent) -> Void
    ) async throws {
        let head: HTTPResponseHead
        let body: AsyncThrowingStream<Data, any Error>
        do {
            (head, body) = try await transport.send(http)
        } catch let error as AgentError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AgentError.network(String(describing: type(of: error)))
        }

        guard (200..<300).contains(head.statusCode) else {
            var data = Data()
            do {
                for try await chunk in body {
                    data.append(chunk)
                    if data.count > 64 * 1024 { break }
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The status line is what counts.
            }
            throw Self.apiError(status: head.statusCode, headers: head.headers, body: data, redact: key)
        }

        var parser = SSEParser()
        var assembler = ClaudeStreamAssembler()
        let quota = AgentQuotaUpdate(anthropicHeaders: head.headers)
        do {
            for try await chunk in body {
                try Task.checkCancellation()
                for event in parser.feed(chunk) {
                    for output in try assembler.handle(event, redact: key) {
                        deliver(Self.attaching(quota, to: output))
                    }
                }
            }
        } catch let error as AgentError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AgentError.network(String(describing: type(of: error)))
        }
        try Task.checkCancellation()
        parser.finish()
        guard assembler.isComplete else {
            throw AgentError.malformedResponse("The stream ended before the message was complete.")
        }
    }

    /// The completed message carries the limits the headers of the answer reported.
    private static func attaching(_ quota: AgentQuotaUpdate, to event: ProviderEvent) -> ProviderEvent {
        guard case .completed(var response) = event else { return event }
        response.quota = quota
        return .completed(response)
    }

    // MARK: Request

    private func httpRequest(for request: ProviderRequest) async throws -> HTTPRequest {
        let base = configuration.baseURL
        let loopback = ["localhost", "127.0.0.1", "::1"].contains(base.host ?? "")
        guard base.scheme == "https" || (base.scheme == "http" && loopback) else { throw AgentError.insecureEndpoint }

        let stored: String?
        do {
            stored = try await secrets.secret(for: configuration.apiKeyAccount)
        } catch let error as AgentError {
            throw error
        } catch {
            throw AgentError.secretStore("The key could not be read.")
        }
        guard let key = stored?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
            key.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F })
        else { throw AgentError.missingAPIKey }

        let body = Self.body(for: request, model: configuration.model, effort: configuration.effort)
        guard let data = try? JSONEncoder().encode(body) else {
            throw AgentError.malformedResponse("The request could not be encoded.")
        }
        return HTTPRequest(
            url: base.appendingPathComponent("v1/messages"),
            headers: [
                "x-api-key": key, "anthropic-version": configuration.apiVersion,
                "content-type": "application/json", "accept": "text/event-stream",
            ], body: data)
    }

    static func body(for request: ProviderRequest, model: String, effort: AgentEffort? = nil) -> JSONValue {
        var object: [String: JSONValue] = [
            "model": .string(model), "max_tokens": .int(request.maxOutputTokens), "stream": true,
            "messages": .array(request.messages.map(wire)),
        ]
        if !request.system.isEmpty { object["system"] = .string(request.system) }
        if let effort { object["output_config"] = ["effort": .string(effort.rawValue)] }
        if !request.tools.isEmpty {
            object["tools"] = .array(
                request.tools.map {
                    ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.inputSchema]
                })
        }
        return .object(object)
    }

    private static func base64Source(mimeType: String, data: Data) -> JSONValue {
        ["type": "base64", "media_type": .string(mimeType), "data": .string(data.base64EncodedString())]
    }

    private static func wire(_ message: AgentMessage) -> JSONValue {
        let blocks = message.content.map { block -> JSONValue in
            switch block {
            case .text(let text):
                ["type": "text", "text": .string(text)]
            case .image(let mimeType, let data):
                ["type": "image", "source": Self.base64Source(mimeType: mimeType, data: data)]
            case .document(let name, let mimeType, let data):
                [
                    "type": "document", "title": .string(name),
                    "source": Self.base64Source(mimeType: mimeType, data: data),
                ]
            case .toolUse(let id, let name, let input):
                ["type": "tool_use", "id": .string(id), "name": .string(name), "input": input]
            case .toolResult(let toolUseID, let content, let isError):
                [
                    "type": "tool_result", "tool_use_id": .string(toolUseID), "content": .string(content),
                    "is_error": .bool(isError),
                ]
            }
        }
        return ["role": .string(message.role.rawValue), "content": .array(blocks)]
    }

    // MARK: Errors

    static func apiError(status: Int, headers: [String: String], body: Data, redact key: String?) -> AgentError {
        var type = "error"
        var message = "HTTP \(status)"
        if let error = JSONValue.parse(body)?["error"] {
            type = error["type"]?.stringValue ?? type
            message = error["message"]?.stringValue ?? message
        }
        let retryAfter = headers["retry-after"].flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
        return .api(status: status, type: type, message: clean(message, key), retryAfter: retryAfter)
    }

    /// Error text from the server: cut, and the key removed in case it is echoed.
    static func clean(_ message: String, _ key: String?) -> String {
        var text = String(message.prefix(500))
        if let key, !key.isEmpty { text = text.replacingOccurrences(of: key, with: "[redacted]") }
        return text
    }
}

/// Turns the events of the Messages API stream into `ProviderEvent`s and collects the whole message.
struct ClaudeStreamAssembler {
    private enum Block {
        case text(String)
        case toolUse(id: String, name: String, json: String)
        case ignored
    }

    private var blocks: [Int: Block] = [:]
    private var usage = TokenUsage()
    private var stopReason: StopReason?
    private(set) var isComplete = false

    mutating func handle(_ event: SSEEvent, redact key: String?) throws -> [ProviderEvent] {
        guard let json = JSONValue.parse(Data(event.data.utf8)), let type = json["type"]?.stringValue ?? event.name
        else { throw AgentError.malformedResponse("An event is not valid JSON.") }
        switch type {
        case "message_start":
            if let payload = json["message"]?["usage"] { merge(payload, replacingInput: true) }
        case "content_block_start":
            return try start(json)
        case "content_block_delta":
            return try delta(json)
        case "content_block_stop":
            break
        case "message_delta":
            if let reason = json["delta"]?["stop_reason"]?.stringValue { stopReason = StopReason(wire: reason) }
            if let payload = json["usage"] { merge(payload, replacingInput: false) }
        case "message_stop":
            return [.completed(try finish())]
        case "error":
            let error = json["error"]
            throw AgentError.api(
                status: error?["type"]?.stringValue == "overloaded_error" ? 529 : 500,
                type: error?["type"]?.stringValue ?? "error",
                message: ClaudeProvider.clean(error?["message"]?.stringValue ?? "Stream error", key), retryAfter: nil)
        default:
            break  // `ping` and event types the API may add later.
        }
        return []
    }

    private mutating func merge(_ payload: JSONValue, replacingInput: Bool) {
        if let value = payload["input_tokens"]?.intValue, replacingInput || value > 0 { usage.inputTokens = value }
        if let value = payload["output_tokens"]?.intValue { usage.outputTokens = value }
        if let value = payload["cache_creation_input_tokens"]?.intValue, replacingInput || value > 0 {
            usage.cacheCreationInputTokens = value
        }
        if let value = payload["cache_read_input_tokens"]?.intValue, replacingInput || value > 0 {
            usage.cacheReadInputTokens = value
        }
    }

    private mutating func start(_ json: JSONValue) throws -> [ProviderEvent] {
        guard let index = json["index"]?.intValue, let block = json["content_block"] else {
            throw AgentError.malformedResponse("A content block has no index.")
        }
        switch block["type"]?.stringValue {
        case "text":
            blocks[index] = .text("")
            if let text = block["text"]?.stringValue, !text.isEmpty {
                blocks[index] = .text(text)
                return [.textDelta(text)]
            }
        case "tool_use":
            guard let id = block["id"]?.stringValue, let name = block["name"]?.stringValue else {
                throw AgentError.malformedResponse("A tool call has no id or name.")
            }
            blocks[index] = .toolUse(id: id, name: name, json: "")
            return [.toolUseStarted(id: id, name: name)]
        default:
            blocks[index] = .ignored
        }
        return []
    }

    private mutating func delta(_ json: JSONValue) throws -> [ProviderEvent] {
        guard let index = json["index"]?.intValue, let delta = json["delta"], let block = blocks[index] else {
            throw AgentError.malformedResponse("A delta refers to an unknown block.")
        }
        switch (block, delta["type"]?.stringValue) {
        case (.text(let text), "text_delta"):
            let piece = delta["text"]?.stringValue ?? ""
            blocks[index] = .text(text + piece)
            return piece.isEmpty ? [] : [.textDelta(piece)]
        case (.toolUse(let id, let name, let partial), "input_json_delta"):
            blocks[index] = .toolUse(id: id, name: name, json: partial + (delta["partial_json"]?.stringValue ?? ""))
        default:
            break  // thinking and signature deltas of blocks this app does not use
        }
        return []
    }

    private mutating func finish() throws -> ProviderResponse {
        var content: [ContentBlock] = []
        for index in blocks.keys.sorted() {
            switch blocks[index] {
            case .text(let text) where !text.isEmpty:
                content.append(.text(text))
            case .toolUse(let id, let name, let json):
                // A call without arguments streams an empty string.
                let source = json.isEmpty ? "{}" : json
                guard let input = JSONValue.parse(Data(source.utf8)), input.objectValue != nil else {
                    throw AgentError.malformedResponse("The arguments of tool '\(name)' are not a JSON object.")
                }
                content.append(.toolUse(id: id, name: name, input: input))
            default:
                break
            }
        }
        guard let stopReason else { throw AgentError.malformedResponse("The message has no stop reason.") }
        isComplete = true
        return ProviderResponse(
            message: AgentMessage(role: .assistant, content: content), stopReason: stopReason, usage: usage)
    }
}

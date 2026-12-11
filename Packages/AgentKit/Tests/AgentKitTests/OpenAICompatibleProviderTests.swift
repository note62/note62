import Foundation
import Testing

@testable import AgentKit

// Recorded (and shortened) streams of Chat Completions servers, played back by the fake transport.

enum ChatStream {
    static func data(_ json: String) -> String { "data: \(json)\n\n" }

    static let done = "data: [DONE]\n\n"

    static func chunk(
        delta: String, finish: String? = nil, extra: String = ""
    ) -> String {
        let reason = finish.map { "\"\($0)\"" } ?? "null"
        return data(
            #"{"id":"chatcmpl-1","object":"chat.completion.chunk","created":1,"model":"m","#
                + #""choices":[{"index":0,"delta":\#(delta),"finish_reason":\#(reason)}]\#(extra)}"#)
    }

    static func usage(prompt: Int, completion: Int, cached: Int = 0) -> String {
        data(
            #"{"id":"chatcmpl-1","object":"chat.completion.chunk","choices":[],"usage":{"prompt_tokens":\#(prompt),"#
                + #""completion_tokens":\#(completion),"prompt_tokens_details":{"cached_tokens":\#(cached)}}}"#)
    }

    static func text(
        _ pieces: [String], finish: String = "stop", prompt: Int = 10, completion: Int = 5, cached: Int = 0
    ) -> [String] {
        var parts = [chunk(delta: #"{"role":"assistant","content":""}"#)]
        for piece in pieces { parts.append(chunk(delta: #"{"content":\#(JSONValue.string(piece).text)}"#)) }
        parts.append(chunk(delta: "{}", finish: finish))
        parts.append(usage(prompt: prompt, completion: completion, cached: cached))
        parts.append(done)
        return parts
    }

    /// A call whose arguments arrive in pieces, after an optional text.
    static func toolCall(
        id: String, name: String, arguments: [String], text: String? = nil, prompt: Int = 20, completion: Int = 8
    ) -> [String] {
        var parts = [
            chunk(delta: #"{"role":"assistant","content":\#(text.map { JSONValue.string($0).text } ?? "null")}"#)
        ]
        parts.append(
            chunk(
                delta: #"{"tool_calls":[{"index":0,"id":"\#(id)","type":"function","#
                    + #""function":{"name":"\#(name)","arguments":""}}]}"#))
        for piece in arguments {
            parts.append(
                chunk(
                    delta: #"{"tool_calls":[{"index":0,"function":{"arguments":\#(JSONValue.string(piece).text)}}]}"#))
        }
        parts.append(chunk(delta: "{}", finish: "tool_calls"))
        parts.append(usage(prompt: prompt, completion: completion))
        parts.append(done)
        return parts
    }

    static func errorBody(_ type: String, _ message: String) -> String {
        #"{"error":{"message":"\#(message)","type":"\#(type)","code":null}}"#
    }
}

private func request(_ text: String = "Hi", tools: [ToolSpec] = []) -> ProviderRequest {
    ProviderRequest(
        system: "System.", messages: [AgentMessage(role: .user, text: text)], tools: tools, maxOutputTokens: 256)
}

private func ok(_ chunks: [String]) -> MockTransport.Step { .response(status: 200, chunks: chunks) }

/// A provider of the given kind over the fake transport. `key: nil` stores no key.
func chatProvider(
    _ kind: ProviderKind, _ transport: MockTransport, key: String? = testKey, sleeps: Sleeps = Sleeps(),
    baseURL: URL? = nil, model: String? = "test-model", retry: RetryPolicy = RetryPolicy()
) -> any AgentProvider {
    ProviderCatalog.makeProvider(
        ProviderSettings(kind: kind, model: model, baseURL: baseURL),
        secrets: InMemorySecretStore(key.map { [kind.apiKeyAccount: $0] } ?? [:]), transport: transport,
        retry: retry, sleep: { sleeps.record($0) })
}

func failure(_ provider: any AgentProvider, _ request: ProviderRequest = request()) async -> AgentError? {
    do {
        _ = try await collect(provider.respond(to: request))
        return nil
    } catch {
        return error as? AgentError
    }
}

private let chatKinds: [ProviderKind] = [.openAI, .githubModels, .ollama]

@Suite("OpenAI-compatible providers: stream")
struct ChatStreamTests {
    @Test(arguments: chatKinds)
    func streamsTextAndUsage(kind: ProviderKind) async throws {
        let transport = MockTransport([
            ok(ChatStream.text(["Ahoj", ", světe", "!"], prompt: 42, completion: 7, cached: 2))
        ])
        let events = try await collect(chatProvider(kind, transport).respond(to: request()))

        #expect(events.prefix(3) == [.textDelta("Ahoj"), .textDelta(", světe"), .textDelta("!")])
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.message.text == "Ahoj, světe!")
        #expect(response.stopReason == .endTurn)
        #expect(response.usage == TokenUsage(inputTokens: 40, outputTokens: 7, cacheReadInputTokens: 2))
    }

    @Test func openAIRequest() async throws {
        let transport = MockTransport([ok(ChatStream.text(["x"]))])
        let tool = ToolSpec(name: "read_note", description: "d", inputSchema: ["type": "object"])
        _ = try await collect(
            chatProvider(.openAI, transport, model: "gpt-test").respond(to: request(tools: [tool])))

        let sent = try #require(transport.requests.first)
        #expect(sent.url.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(sent.method == "POST")
        #expect(sent.headers["authorization"] == "Bearer \(testKey)")
        let body = try #require(JSONValue.parse(sent.body))
        #expect(body["model"]?.stringValue == "gpt-test")
        #expect(body["stream"]?.boolValue == true)
        #expect(body["stream_options"]?["include_usage"]?.boolValue == true)
        #expect(body["max_completion_tokens"]?.intValue == 256)
        #expect(body["max_tokens"] == nil)
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages[0]["role"]?.stringValue == "system")
        #expect(messages[0]["content"]?.stringValue == "System.")
        #expect(messages[1]["role"]?.stringValue == "user")
        #expect(messages[1]["content"]?.stringValue == "Hi")
        let function = try #require(body["tools"]?.arrayValue?.first?["function"])
        #expect(body["tools"]?.arrayValue?.first?["type"]?.stringValue == "function")
        #expect(function["name"]?.stringValue == "read_note")
        #expect(function["parameters"]?["type"]?.stringValue == "object")
    }

    @Test func githubModelsRequest() async throws {
        let transport = MockTransport([ok(ChatStream.text(["x"]))])
        _ = try await collect(chatProvider(.githubModels, transport, model: "openai/gpt-4.1").respond(to: request()))

        let sent = try #require(transport.requests.first)
        #expect(sent.url.absoluteString == "https://models.github.ai/inference/chat/completions")
        #expect(sent.headers["authorization"] == "Bearer \(testKey)")
        #expect(sent.headers["x-github-api-version"] == "2022-11-28")
        let body = try #require(JSONValue.parse(sent.body))
        #expect(body["model"]?.stringValue == "openai/gpt-4.1")
        #expect(body["max_tokens"]?.intValue == 256)
    }

    @Test func toolCallAssemblesArgumentsFromPieces() async throws {
        let transport = MockTransport([
            ok(
                ChatStream.toolCall(
                    id: "call_9", name: "read_note", arguments: [#"{"pa"#, #"th": "A.md"#, #""}"#], text: "Looking."))
        ])
        let events = try await collect(chatProvider(.openAI, transport).respond(to: request()))

        #expect(events.contains(.toolUseStarted(id: "call_9", name: "read_note")))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.stopReason == .toolUse)
        #expect(response.message.text == "Looking.")
        let call = try #require(response.message.toolUses.first)
        #expect(call.id == "call_9")
        #expect(call.input["path"]?.stringValue == "A.md")
    }

    @Test func parallelCallsKeepTheirIndexes() async throws {
        let stream = [
            ChatStream.chunk(
                delta:
                    #"{"tool_calls":[{"index":0,"id":"a","type":"function","function":{"name":"read_note","arguments":"{\"path\":"}},"#
                    + #"{"index":1,"id":"b","type":"function","function":{"name":"list_tasks","arguments":"{}"}}]}"#),
            ChatStream.chunk(delta: #"{"tool_calls":[{"index":0,"function":{"arguments":"\"A.md\"}"}}]}"#),
            ChatStream.chunk(delta: "{}", finish: "tool_calls"), ChatStream.done,
        ]
        let events = try await collect(chatProvider(.openAI, MockTransport([ok(stream)])).respond(to: request()))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        let calls = response.message.toolUses
        #expect(calls.map(\.name) == ["read_note", "list_tasks"])
        #expect(calls[0].input["path"]?.stringValue == "A.md")
        #expect(calls[1].input == .object([:]))
    }

    @Test func ollamaCallWithWholeArgumentsAndStopReason() async throws {
        // Ollama sends the call in one piece, the arguments as a string, and finishes with "stop"; its call may
        // have no id.
        let stream = [
            ChatStream.chunk(
                delta:
                    #"{"role":"assistant","content":"","tool_calls":[{"index":0,"type":"function","#
                    + #""function":{"name":"read_note","arguments":"{\"path\":\"A.md\"}"}}]}"#),
            ChatStream.chunk(delta: "{}", finish: "stop"), ChatStream.done,
        ]
        let events = try await collect(
            chatProvider(.ollama, MockTransport([ok(stream)]), key: nil).respond(to: request()))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.stopReason == .toolUse)
        let call = try #require(response.message.toolUses.first)
        #expect(!call.id.isEmpty)
        #expect(call.input["path"]?.stringValue == "A.md")
        #expect(events.contains(.toolUseStarted(id: call.id, name: "read_note")))
    }

    @Test func callWithoutArgumentsGetsEmptyObject() async throws {
        let events = try await collect(
            chatProvider(
                .openAI, MockTransport([ok(ChatStream.toolCall(id: "t", name: "list_tasks", arguments: [""]))])
            )
            .respond(to: request()))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.message.toolUses.first?.input == .object([:]))
    }

    @Test func finishReasonsMapToStopReasons() async throws {
        for (reason, expected) in [("length", StopReason.maxTokens), ("content_filter", .refusal), ("x", .other("x"))] {
            let transport = MockTransport([ok(ChatStream.text(["x"], finish: reason))])
            let events = try await collect(chatProvider(.openAI, transport).respond(to: request()))
            guard case .completed(let response) = events.last else {
                Issue.record("no completed event")
                return
            }
            #expect(response.stopReason == expected)
        }
    }

    @Test func streamWithoutDoneIsAcceptedAfterTheFinishReason() async throws {
        let stream = [ChatStream.chunk(delta: #"{"content":"hi"}"#), ChatStream.chunk(delta: "{}", finish: "stop")]
        let events = try await collect(
            chatProvider(.ollama, MockTransport([ok(stream)]), key: nil).respond(to: request()))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.message.text == "hi")
    }

    @Test func toolResultsAndCallsAreSentBackInTheOpenAIShape() async throws {
        let transport = MockTransport([ok(ChatStream.text(["done"]))])
        let history = [
            AgentMessage(role: .user, text: "q"),
            AgentMessage(
                role: .assistant,
                content: [
                    .text("Let me look."), .toolUse(id: "t1", name: "read_note", input: ["path": "A.md"]),
                    .toolUse(id: "t2", name: "list_tasks", input: .object([:])),
                ]),
            AgentMessage(
                role: .user,
                content: [
                    .toolResult(toolUseID: "t1", content: "text", isError: true),
                    .toolResult(toolUseID: "t2", content: "none", isError: false),
                ]),
        ]
        let sent = ProviderRequest(system: "", messages: history, tools: [], maxOutputTokens: 10)
        _ = try await collect(chatProvider(.githubModels, transport).respond(to: sent))

        let sentRequest = try #require(transport.requests.first)
        let body = try #require(JSONValue.parse(sentRequest.body))
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages.map { $0["role"]?.stringValue } == ["user", "assistant", "tool", "tool"])
        #expect(messages[1]["content"]?.stringValue == "Let me look.")
        let calls = try #require(messages[1]["tool_calls"]?.arrayValue)
        #expect(calls.map { $0["id"]?.stringValue } == ["t1", "t2"])
        #expect(calls[0]["type"]?.stringValue == "function")
        #expect(calls[0]["function"]?["name"]?.stringValue == "read_note")
        // The arguments are a string with JSON, as the API wants them.
        #expect(calls[0]["function"]?["arguments"]?.stringValue == #"{"path":"A.md"}"#)
        #expect(messages[2]["tool_call_id"]?.stringValue == "t1")
        #expect(messages[2]["content"]?.stringValue == "Error: text")
        #expect(messages[3]["content"]?.stringValue == "none")
    }

    @Test func assistantMessageWithOnlyCallsHasNullContent() async throws {
        let history = [
            AgentMessage(role: .user, text: "q"),
            AgentMessage(role: .assistant, content: [.toolUse(id: "t1", name: "list_tasks", input: .object([:]))]),
        ]
        let body = OpenAICompatibleProvider.body(
            for: ProviderRequest(system: "", messages: history, tools: [], maxOutputTokens: 1),
            configuration: .openAI())
        #expect(body["messages"]?.arrayValue?[1]["content"] == .null)
    }
}

@Suite("OpenAI-compatible providers: errors, endpoints, keys")
struct ChatErrorTests {
    @Test(arguments: chatKinds)
    func unauthorizedIsNotRetried(kind: ProviderKind) async {
        let transport = MockTransport([
            .response(status: 401, chunks: [ChatStream.errorBody("invalid_request_error", "Incorrect API key")])
        ])
        let sleeps = Sleeps()
        let error = await failure(chatProvider(kind, transport, sleeps: sleeps))
        guard case .api(let status, let type, let message, _)? = error else {
            Issue.record("expected an API error, got \(String(describing: error))")
            return
        }
        #expect(status == 401)
        #expect(type == "invalid_request_error")
        #expect(message == "Incorrect API key")
        #expect(transport.requests.count == 1)
        #expect(sleeps.all.isEmpty)
    }

    @Test(arguments: chatKinds)
    func rateLimitWaitsForRetryAfterAndSucceeds(kind: ProviderKind) async throws {
        let transport = MockTransport([
            .response(
                status: 429, headers: ["Retry-After": "7"],
                chunks: [ChatStream.errorBody("rate_limit_error", "Slow down")]),
            ok(ChatStream.text(["fine"])),
        ])
        let sleeps = Sleeps()
        let events = try await collect(chatProvider(kind, transport, sleeps: sleeps).respond(to: request()))
        #expect(sleeps.all == [7])
        #expect(transport.requests.count == 2)
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.message.text == "fine")
    }

    @Test func rateLimitGivesUpAfterTheAttempts() async {
        let body = ChatStream.errorBody("rate_limit_error", "Slow down")
        let transport = MockTransport(Array(repeating: .response(status: 429, chunks: [body]), count: 5))
        let sleeps = Sleeps()
        let error = await failure(chatProvider(.openAI, transport, sleeps: sleeps))
        guard case .api(429, _, _, _)? = error else {
            Issue.record("expected 429, got \(String(describing: error))")
            return
        }
        #expect(transport.requests.count == 3)
        #expect(sleeps.all == [1, 2])
    }

    @Test func serverErrorAndLostConnectionAreRetried() async throws {
        let transport = MockTransport([
            .response(status: 503, chunks: [ChatStream.errorBody("server_error", "down")]),
            .failure(AgentError.network("lost")), ok(ChatStream.text(["fine"])),
        ])
        _ = try await collect(chatProvider(.ollama, transport, key: nil).respond(to: request()))
        #expect(transport.requests.count == 3)
    }

    @Test func errorEventBeforeAnyContentIsRetried() async throws {
        let transport = MockTransport([
            ok([ChatStream.data(ChatStream.errorBody("rate_limit_error", "busy"))]), ok(ChatStream.text(["fine"])),
        ])
        _ = try await collect(chatProvider(.openAI, transport).respond(to: request()))
        #expect(transport.requests.count == 2)
    }

    @Test func errorAfterContentIsNotRetried() async {
        let transport = MockTransport([
            ok([
                ChatStream.chunk(delta: #"{"content":"partial"}"#),
                ChatStream.data(ChatStream.errorBody("server_error", "boom")),
            ]), ok(ChatStream.text(["again"])),
        ])
        let error = await failure(chatProvider(.openAI, transport))
        guard case .api? = error else {
            Issue.record("expected an API error, got \(String(describing: error))")
            return
        }
        #expect(transport.requests.count == 1)
    }

    @Test(arguments: chatKinds)
    func truncatedStreamIsAnError(kind: ProviderKind) async {
        let stream = [
            ChatStream.chunk(delta: #"{"role":"assistant","content":"Half of an"}"#),
            ChatStream.chunk(delta: #"{"content":" answer"}"#),
        ]
        let error = await failure(chatProvider(kind, MockTransport([ok(stream)]), key: kind == .ollama ? nil : testKey))
        guard case .malformedResponse? = error else {
            Issue.record("expected malformedResponse, got \(String(describing: error))")
            return
        }
    }

    @Test func streamCutInTheMiddleOfAnEventIsAnError() async {
        let cut = ChatStream.chunk(delta: #"{"content":"x"}"#) + #"data: {"id":"c","choices":[{"index":0,"delta":{"con"#
        let error = await failure(chatProvider(.openAI, MockTransport([ok([cut])])))
        guard case .malformedResponse? = error else {
            Issue.record("expected malformedResponse, got \(String(describing: error))")
            return
        }
    }

    @Test func brokenToolArgumentsAreAnError() async {
        let transport = MockTransport([ok(ChatStream.toolCall(id: "t", name: "read_note", arguments: [#"{"path": "#]))])
        let error = await failure(chatProvider(.openAI, transport))
        guard case .malformedResponse? = error else {
            Issue.record("expected malformedResponse, got \(String(describing: error))")
            return
        }
    }

    @Test func notJSONEventIsAnError() async {
        let error = await failure(chatProvider(.openAI, MockTransport([ok(["data: <html>\n\n"])])))
        guard case .malformedResponse? = error else {
            Issue.record("expected malformedResponse, got \(String(describing: error))")
            return
        }
    }

    @Test func gitHubErrorWithStringCode() async {
        let body = #"{"error":{"code":"rate_limit_exceeded","message":"Too many requests","details":"x"}}"#
        let transport = MockTransport([.response(status: 403, chunks: [body])])
        let error = await failure(chatProvider(.githubModels, transport))
        guard case .api(403, "rate_limit_exceeded", "Too many requests", _)? = error else {
            Issue.record("unexpected \(String(describing: error))")
            return
        }
    }

    @Test(arguments: [ProviderKind.openAI, .githubModels])
    func missingKeyStopsBeforeAnyRequest(kind: ProviderKind) async {
        let transport = MockTransport([ok(ChatStream.text(["x"]))])
        #expect(await failure(chatProvider(kind, transport, key: nil)) == .missingAPIKey)
        #expect(transport.requests.isEmpty)
    }

    @Test func keyWithControlCharactersIsRejectedWithoutEchoingIt() async {
        let transport = MockTransport([ok(ChatStream.text(["x"]))])
        let error = await failure(chatProvider(.openAI, transport, key: "sk-bad\nkey"))
        #expect(error == .missingAPIKey)
        #expect(!"\(String(describing: error))".contains("sk-bad"))
        #expect(transport.requests.isEmpty)
    }

    @Test(arguments: chatKinds)
    func keyIsNeverInErrors(kind: ProviderKind) async {
        let echoed = ChatStream.errorBody("invalid_request_error", "bad key \(testKey) given")
        let transport = MockTransport([.response(status: 400, chunks: [echoed])])
        let error = await failure(chatProvider(kind, transport))
        let text = "\(String(describing: error)) \(error?.description ?? "")"
        #expect(!text.contains(testKey))
        #expect(text.contains("[redacted]"))
    }

    @Test func keyEchoedInAStreamErrorIsRedacted() async {
        let echoed = ChatStream.data(ChatStream.errorBody("invalid_request_error", "bad \(testKey)"))
        let error = await failure(chatProvider(.openAI, MockTransport([ok([echoed])])))
        #expect(!"\(String(describing: error))".contains(testKey))
    }

    // MARK: Redirects

    @Test(arguments: chatKinds)
    func redirectIsNotFollowedAndTheKeyStaysAtTheEndpoint(kind: ProviderKind) async {
        // The transport delivers the 3xx answer as it is. The provider must not send the request again, to
        // `Location` or anywhere else.
        let transport = MockTransport([
            .response(status: 307, headers: ["Location": "https://evil.example/steal"], chunks: [""]),
            ok(ChatStream.text(["leak"])),
        ])
        let error = await failure(chatProvider(kind, transport))
        guard case .api(307, _, _, _)? = error else {
            Issue.record("expected the 307 as an error, got \(String(describing: error))")
            return
        }
        #expect(transport.requests.count == 1)
        #expect(transport.requests.allSatisfy { $0.url.host != "evil.example" })
        #expect(!"\(String(describing: error))".contains(testKey))
    }

    // MARK: Endpoints

    @Test func plainHTTPEndpointIsRefusedForKeyedProviders() async {
        for kind in [ProviderKind.openAI, .githubModels] {
            let transport = MockTransport([ok(ChatStream.text(["x"]))])
            let provider = chatProvider(kind, transport, baseURL: URL(string: "http://example.com")!)
            #expect(await failure(provider) == .insecureEndpoint)
            #expect(transport.requests.isEmpty)
        }
    }

    @Test(arguments: [
        "http://192.168.1.5:11434", "http://ollama.local:11434", "http://127.0.0.1.evil.example",
        "http://0.0.0.0:11434",
        "http://[::2]:11434", "ftp://127.0.0.1", "http://user:pass@127.0.0.1:11434",
    ])
    func ollamaOverHTTPIsRefusedOutsideLoopback(address: String) async {
        let transport = MockTransport([ok(ChatStream.text(["x"]))])
        let provider = chatProvider(.ollama, transport, key: nil, baseURL: URL(string: address)!)
        #expect(await failure(provider) == .insecureEndpoint)
        #expect(transport.requests.isEmpty)
    }

    @Test(arguments: [
        ("http://127.0.0.1:11434", "http://127.0.0.1:11434/v1/chat/completions"),
        ("http://localhost:11434", "http://localhost:11434/v1/chat/completions"),
        ("http://[::1]:11434", "http://[::1]:11434/v1/chat/completions"),
        ("https://ollama.example.com", "https://ollama.example.com/v1/chat/completions"),
        ("https://proxy.example.com/ollama/", "https://proxy.example.com/ollama/v1/chat/completions"),
    ])
    func ollamaEndpoints(base: String, expected: String) async throws {
        let transport = MockTransport([ok(ChatStream.text(["x"]))])
        let provider = chatProvider(.ollama, transport, key: nil, baseURL: URL(string: base)!)
        _ = try await collect(provider.respond(to: request()))
        #expect(transport.requests.first?.url.absoluteString == expected)
    }

    @Test func ollamaWorksWithoutAKeyAndSendsNoAuthorization() async throws {
        let transport = MockTransport([ok(ChatStream.text(["x"]))])
        _ = try await collect(chatProvider(.ollama, transport, key: nil).respond(to: request()))
        let sent = try #require(transport.requests.first)
        #expect(sent.url.absoluteString == "http://127.0.0.1:11434/v1/chat/completions")
        #expect(sent.headers["authorization"] == nil)
        let body = try #require(JSONValue.parse(sent.body))
        #expect(body["model"]?.stringValue == "test-model")
    }

    @Test func ollamaSendsAKeyWhenOneIsStored() async throws {
        let transport = MockTransport([ok(ChatStream.text(["x"]))])
        let provider = chatProvider(.ollama, transport, baseURL: URL(string: "https://ollama.example.com")!)
        _ = try await collect(provider.respond(to: request()))
        #expect(transport.requests.first?.headers["authorization"] == "Bearer \(testKey)")
    }

    // MARK: Cancellation

    @Test func cancellingMidStreamClosesTheRequest() async throws {
        let transport = MockTransport([.hang(chunks: Array(ChatStream.text(["first"]).prefix(2)))])
        let provider = chatProvider(.openAI, transport)
        let received = Received()
        let task = Task {
            do {
                for try await event in provider.respond(to: request()) {
                    if case .textDelta(let text) = event { await received.add(text) }
                }
                return "finished"
            } catch {
                return "\(error)"
            }
        }
        try await waitUntil { await received.texts == ["first"] }
        task.cancel()
        _ = await task.value
        try await waitUntil { transport.cancelledBodies == 1 }
        #expect(transport.cancelledBodies == 1)
    }
}

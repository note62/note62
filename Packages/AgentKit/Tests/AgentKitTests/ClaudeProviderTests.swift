import Foundation
import Testing

@testable import AgentKit

private func request(_ text: String = "Hi", tools: [ToolSpec] = []) -> ProviderRequest {
    ProviderRequest(
        system: "System.", messages: [AgentMessage(role: .user, text: text)], tools: tools, maxOutputTokens: 256)
}

private func ok(_ chunks: [String]) -> MockTransport.Step { .response(status: 200, chunks: chunks) }

@Suite("Claude provider: stream")
struct ClaudeStreamTests {
    @Test func streamsTextAndUsage() async throws {
        let transport = MockTransport([ok(Stream.text(["Ahoj", ", světe", "!"], input: 42, output: 7))])
        let events = try await collect(claude(transport).respond(to: request()))

        #expect(events.prefix(3) == [.textDelta("Ahoj"), .textDelta(", světe"), .textDelta("!")])
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.message.text == "Ahoj, světe!")
        #expect(response.stopReason == .endTurn)
        #expect(response.usage.inputTokens == 42)
        #expect(response.usage.outputTokens == 7)
    }

    @Test func requestHasHeadersAndBody() async throws {
        let transport = MockTransport([ok(Stream.text(["x"]))])
        let tool = ToolSpec(name: "read_note", description: "d", inputSchema: ["type": "object"])
        _ = try await collect(claude(transport, model: "claude-opus-5-5").respond(to: request(tools: [tool])))

        let sent = try #require(transport.requests.first)
        #expect(sent.url.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(sent.method == "POST")
        #expect(sent.headers["x-api-key"] == testKey)
        #expect(sent.headers["anthropic-version"] == "2023-06-01")
        let body = try #require(JSONValue.parse(sent.body))
        #expect(body["model"]?.stringValue == "claude-opus-5-5")
        #expect(body["stream"]?.boolValue == true)
        #expect(body["max_tokens"]?.intValue == 256)
        #expect(body["system"]?.stringValue == "System.")
        #expect(body["messages"]?.arrayValue?.first?["content"]?.arrayValue?.first?["text"]?.stringValue == "Hi")
        #expect(body["tools"]?.arrayValue?.first?["name"]?.stringValue == "read_note")
        #expect(body["tools"]?.arrayValue?.first?["input_schema"]?["type"]?.stringValue == "object")
    }

    @Test func toolUseAssemblesArgumentsFromPieces() async throws {
        let transport = MockTransport([
            ok(
                Stream.toolUse(
                    id: "toolu_9", name: "read_note", json: [#"{"pa"#, #"th": "A.md"#, #""}"#], text: "Looking."))
        ])
        let events = try await collect(claude(transport).respond(to: request()))

        #expect(events.contains(.toolUseStarted(id: "toolu_9", name: "read_note")))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.stopReason == .toolUse)
        #expect(response.message.text == "Looking.")
        let call = try #require(response.message.toolUses.first)
        #expect(call.id == "toolu_9")
        #expect(call.input["path"]?.stringValue == "A.md")
    }

    @Test func toolCallWithoutArgumentsGetsEmptyObject() async throws {
        let transport = MockTransport([ok(Stream.toolUse(id: "t", name: "list_tasks", json: [""]))])
        let events = try await collect(claude(transport).respond(to: request()))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.message.toolUses.first?.input == .object([:]))
    }

    @Test func toolResultsAreSentBack() async throws {
        let transport = MockTransport([ok(Stream.text(["done"]))])
        let history = [
            AgentMessage(role: .user, text: "q"),
            AgentMessage(role: .assistant, content: [.toolUse(id: "t1", name: "read_note", input: ["path": "A.md"])]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "t1", content: "text", isError: true)]),
        ]
        let sent = ProviderRequest(system: "", messages: history, tools: [], maxOutputTokens: 10)
        _ = try await collect(claude(transport).respond(to: sent))

        let sentRequest = try #require(transport.requests.first)
        let body = try #require(JSONValue.parse(sentRequest.body))
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(body["system"] == nil)
        #expect(messages[1]["content"]?.arrayValue?.first?["type"]?.stringValue == "tool_use")
        let result = try #require(messages[2]["content"]?.arrayValue?.first)
        #expect(result["type"]?.stringValue == "tool_result")
        #expect(result["tool_use_id"]?.stringValue == "t1")
        #expect(result["is_error"]?.boolValue == true)
    }

    @Test func eventsSplitAcrossChunksAndInsideCharacters() async throws {
        let whole = Stream.text(["Příliš žluťoučký kůň"]).joined()
        let bytes = Array(whole.utf8)
        // 7 bytes cut some of the two-byte characters in half.
        let transport = ByteChunkTransport(
            chunks: stride(from: 0, to: bytes.count, by: 7).map {
                Data(bytes[$0..<min($0 + 7, bytes.count)])
            })
        let events = try await collect(
            ClaudeProvider(secrets: InMemorySecretStore(["anthropic-api-key": testKey]), transport: transport)
                .respond(to: request()))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.message.text == "Příliš žluťoučký kůň")
    }

    @Test func unknownEventsAndThinkingBlocksAreIgnored() async throws {
        let parts = [
            Stream.start(),
            Stream.event(
                "content_block_start",
                #"{"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#),
            Stream.event(
                "content_block_delta",
                #"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hm"}}"#),
            Stream.event(
                "content_block_delta",
                #"{"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}"#),
            Stream.event("content_block_stop", #"{"type":"content_block_stop","index":0}"#),
            Stream.event("future_event", #"{"type":"future_event"}"#),
            Stream.event(
                "content_block_start",
                #"{"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#),
            Stream.event(
                "content_block_delta",
                #"{"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"ok"}}"#),
            Stream.end(stop: "end_turn", output: 3),
        ]
        let events = try await collect(claude(MockTransport([ok(parts)])).respond(to: request()))
        guard case .completed(let response) = events.last else {
            Issue.record("no completed event")
            return
        }
        #expect(response.message.content == [.text("ok")])
    }
}

/// Delivers raw byte chunks (they may cut a UTF-8 character in two).
private final class ByteChunkTransport: HTTPTransport, @unchecked Sendable {
    let chunks: [Data]
    init(chunks: [Data]) { self.chunks = chunks }

    func send(_ request: HTTPRequest) async throws -> (
        head: HTTPResponseHead, body: AsyncThrowingStream<Data, any Error>
    ) {
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream()
        for chunk in chunks { continuation.yield(chunk) }
        continuation.finish()
        return (HTTPResponseHead(statusCode: 200), stream)
    }
}

@Suite("Claude provider: errors and retries")
struct ClaudeErrorTests {
    private func apiError(_ provider: ClaudeProvider) async -> AgentError? {
        do {
            _ = try await collect(provider.respond(to: request()))
            return nil
        } catch {
            return error as? AgentError
        }
    }

    @Test func clientErrorIsNotRetried() async {
        let transport = MockTransport([
            .response(status: 401, chunks: [Stream.errorBody("authentication_error", "invalid x-api-key")])
        ])
        let sleeps = Sleeps()
        let error = await apiError(claude(transport, sleeps: sleeps))

        #expect(error == .api(status: 401, type: "authentication_error", message: "invalid x-api-key", retryAfter: nil))
        #expect(transport.requests.count == 1)
        #expect(sleeps.all.isEmpty)
    }

    @Test func rateLimitWaitsForRetryAfterAndSucceeds() async throws {
        let transport = MockTransport([
            .response(
                status: 429, headers: ["Retry-After": "7"], chunks: [Stream.errorBody("rate_limit_error", "slow")]),
            ok(Stream.text(["fine"])),
        ])
        let sleeps = Sleeps()
        let events = try await collect(claude(transport, sleeps: sleeps).respond(to: request()))

        #expect(transport.requests.count == 2)
        #expect(sleeps.all == [7])
        #expect(events.contains(.textDelta("fine")))
    }

    @Test func overloadedBacksOffExponentiallyThenGivesUp() async {
        let overloaded = MockTransport.Step.response(
            status: 529, chunks: [Stream.errorBody("overloaded_error", "Overloaded")])
        let transport = MockTransport([overloaded, overloaded, overloaded, ok(Stream.text(["never"]))])
        let sleeps = Sleeps()
        let error = await apiError(claude(transport, sleeps: sleeps, retry: RetryPolicy(maxAttempts: 3)))

        #expect(transport.requests.count == 3)
        #expect(sleeps.all == [1, 2])
        guard case .api(let status, let type, _, _)? = error else {
            Issue.record("expected an API error")
            return
        }
        #expect(status == 529)
        #expect(type == "overloaded_error")
    }

    @Test func retryDelayIsCapped() {
        let policy = RetryPolicy(maxAttempts: 10, baseDelay: 1, maxDelay: 30)
        #expect(policy.delay(afterAttempt: 8, retryAfter: nil) == 30)
        #expect(policy.delay(afterAttempt: 1, retryAfter: 600) == 30)
    }

    @Test func serverErrorAndLostConnectionAreRetried() async throws {
        let transport = MockTransport([
            .response(status: 500, chunks: [Stream.errorBody("api_error", "boom")]),
            .failure(AgentError.network("reset")),
            ok(Stream.text(["back"])),
        ])
        let events = try await collect(claude(transport).respond(to: request()))
        #expect(transport.requests.count == 3)
        #expect(events.contains(.textDelta("back")))
    }

    @Test func overloadedEventBeforeAnyContentIsRetried() async throws {
        let transport = MockTransport([
            ok([Stream.start(), Stream.event("error", Stream.errorBody("overloaded_error", "Overloaded"))]),
            ok(Stream.text(["second try"])),
        ])
        let events = try await collect(claude(transport).respond(to: request()))
        #expect(transport.requests.count == 2)
        #expect(events.contains(.textDelta("second try")))
    }

    @Test func errorAfterContentIsNotRetried() async {
        var parts = Stream.text(["partial"])
        parts.removeLast(2)  // no message_delta and message_stop
        parts.append(Stream.event("error", Stream.errorBody("overloaded_error", "Overloaded")))
        let transport = MockTransport([ok(parts), ok(Stream.text(["again"]))])
        var seen: [ProviderEvent] = []
        var failure: AgentError?
        do {
            for try await event in claude(transport).respond(to: request()) { seen.append(event) }
        } catch {
            failure = error as? AgentError
        }
        #expect(seen == [.textDelta("partial")])
        #expect(transport.requests.count == 1)
        guard case .api(_, "overloaded_error", _, _)? = failure else {
            Issue.record("expected overloaded")
            return
        }
    }

    @Test func truncatedStreamIsAnError() async {
        var parts = Stream.text(["cut"])
        parts.removeLast(2)
        let error = await apiError(claude(MockTransport([ok(parts)])))
        guard case .malformedResponse? = error else {
            Issue.record("expected malformedResponse, got \(String(describing: error))")
            return
        }
    }

    @Test func brokenToolArgumentsAreAnError() async {
        let transport = MockTransport([ok(Stream.toolUse(id: "t", name: "read_note", json: [#"{"path": "#]))])
        let error = await apiError(claude(transport))
        guard case .malformedResponse? = error else {
            Issue.record("expected malformedResponse")
            return
        }
    }

    @Test func missingKeyStopsBeforeAnyRequest() async {
        let transport = MockTransport([ok(Stream.text(["x"]))])
        let error = await apiError(claude(transport, key: nil))
        #expect(error == .missingAPIKey)
        #expect(transport.requests.isEmpty)
    }

    @Test func keyWithControlCharactersIsRejectedWithoutEchoingIt() async {
        let transport = MockTransport([ok(Stream.text(["x"]))])
        let error = await apiError(claude(transport, key: "sk-ant-bad\nkey"))
        #expect(error == .missingAPIKey)
        #expect(!"\(String(describing: error))".contains("sk-ant"))
        #expect(transport.requests.isEmpty)
    }

    @Test func keyIsNeverInErrorsOrDescriptions() async {
        let echoed = Stream.errorBody("invalid_request_error", "bad key \(testKey) given")
        let transport = MockTransport([.response(status: 400, chunks: [echoed])])
        let error = await apiError(claude(transport))
        let text = "\(String(describing: error)) \(error?.description ?? "")"
        #expect(!text.contains(testKey))
        #expect(text.contains("[redacted]"))
    }

    @Test func plainHTTPEndpointIsRefused() async {
        let provider = ClaudeProvider(
            configuration: ClaudeConfiguration(baseURL: URL(string: "http://example.com")!),
            secrets: InMemorySecretStore(["anthropic-api-key": testKey]), transport: MockTransport([]))
        #expect(await apiError(provider) == .insecureEndpoint)
    }

    @Test func loopbackHTTPIsAllowedForLocalProxies() async throws {
        let transport = MockTransport([ok(Stream.text(["x"]))])
        let provider = ClaudeProvider(
            configuration: ClaudeConfiguration(baseURL: URL(string: "http://127.0.0.1:8080")!),
            secrets: InMemorySecretStore(["anthropic-api-key": testKey]), transport: transport)
        _ = try await collect(provider.respond(to: request()))
        #expect(transport.requests.first?.url.absoluteString == "http://127.0.0.1:8080/v1/messages")
    }
}

@Suite("Claude provider: cancellation")
struct ClaudeCancellationTests {
    @Test func cancellingMidStreamClosesTheRequest() async throws {
        let transport = MockTransport([.hang(chunks: Array(Stream.text(["first"]).prefix(4)))])
        let provider = claude(transport)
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

actor Received {
    private(set) var texts: [String] = []
    func add(_ text: String) { texts.append(text) }
}

/// Polls a condition for up to five seconds.
func waitUntil(_ condition: @Sendable () async -> Bool) async throws {
    for _ in 0..<500 {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    Issue.record("The condition did not become true in time.")
}

@Suite("SSE parser")
struct SSEParserTests {
    @Test func parsesEventsWithCRLFAndComments() {
        var parser = SSEParser()
        let text = ": comment\r\nevent: a\r\ndata: 1\r\n\r\nevent: b\ndata: x\ndata: y\n\n"
        let events = parser.feed(Data(text.utf8))
        #expect(events == [SSEEvent(name: "a", data: "1"), SSEEvent(name: "b", data: "x\ny")])
    }

    @Test func lineEndSplitAcrossChunks() {
        var parser = SSEParser()
        var events = parser.feed(Data("data: 1\r".utf8))
        events += parser.feed(Data("\n\r".utf8))
        events += parser.feed(Data("\ndata: 2\n\n".utf8))
        #expect(events == [SSEEvent(name: nil, data: "1"), SSEEvent(name: nil, data: "2")])
    }

    @Test func unfinishedEventIsDropped() {
        var parser = SSEParser()
        #expect(parser.feed(Data("data: 1\n".utf8)).isEmpty)
        parser.finish()
        #expect(parser.feed(Data("\n".utf8)).isEmpty)
    }
}

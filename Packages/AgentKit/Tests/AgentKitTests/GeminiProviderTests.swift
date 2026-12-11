import Foundation
import Testing

@testable import AgentKit

// Recorded (and shortened) streams of `streamGenerateContent?alt=sse`, played back by the fake transport.

enum GeminiStream {
    static func data(_ json: String) -> String { "data: \(json)\n\n" }

    static func text(
        _ pieces: [String], finish: String = "STOP", prompt: Int = 10, candidates: Int = 5, thoughts: Int = 0,
        cached: Int = 0
    ) -> [String] {
        var parts: [String] = []
        for (offset, piece) in pieces.enumerated() {
            let last = offset == pieces.count - 1
            let tail =
                last
                ? #","finishReason":"\#(finish)"}],"usageMetadata":{"promptTokenCount":\#(prompt),"#
                    + #""candidatesTokenCount":\#(candidates),"thoughtsTokenCount":\#(thoughts),"#
                    + #""cachedContentTokenCount":\#(cached)}}"#
                : "}]}"
            parts.append(
                data(
                    #"{"candidates":[{"content":{"role":"model","parts":[{"text":\#(JSONValue.string(piece).text)}]}"#
                        + tail))
        }
        return parts
    }

    static func functionCall(
        name: String, args: String, signature: String? = nil, finish: String = "STOP"
    ) -> [String] {
        let sig = signature.map { #","thoughtSignature":"\#($0)""# } ?? ""
        return [
            data(
                #"{"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"\#(name)","args":\#(args)}\#(sig)}]},"#
                    + #""finishReason":"\#(finish)"}],"usageMetadata":{"promptTokenCount":20,"candidatesTokenCount":8}}"#
            )
        ]
    }

    static func errorBody(_ status: String, _ code: Int, _ message: String) -> String {
        #"{"error":{"code":\#(code),"message":"\#(message)","status":"\#(status)"}}"#
    }
}

private func request(_ text: String = "Hi", tools: [ToolSpec] = []) -> ProviderRequest {
    ProviderRequest(
        system: "System.", messages: [AgentMessage(role: .user, text: text)], tools: tools, maxOutputTokens: 256)
}

private func ok(_ chunks: [String]) -> MockTransport.Step { .response(status: 200, chunks: chunks) }

private func gemini(
    _ transport: MockTransport, key: String? = testKey, sleeps: Sleeps = Sleeps(), baseURL: URL? = nil,
    model: String? = "gemini-test"
) -> any AgentProvider {
    chatProvider(.gemini, transport, key: key, sleeps: sleeps, baseURL: baseURL, model: model)
}

private func completed(_ events: [ProviderEvent]) -> ProviderResponse? {
    if case .completed(let response)? = events.last { return response }
    return nil
}

@Suite("Gemini provider: stream")
struct GeminiStreamTests {
    @Test func streamsTextAndUsage() async throws {
        let transport = MockTransport([
            ok(GeminiStream.text(["Ahoj", ", světe", "!"], prompt: 42, candidates: 7, thoughts: 3, cached: 2))
        ])
        let events = try await collect(gemini(transport).respond(to: request()))

        #expect(events.prefix(3) == [.textDelta("Ahoj"), .textDelta(", světe"), .textDelta("!")])
        let response = try #require(completed(events))
        #expect(response.message.text == "Ahoj, světe!")
        #expect(response.stopReason == .endTurn)
        #expect(response.usage == TokenUsage(inputTokens: 40, outputTokens: 10, cacheReadInputTokens: 2))
    }

    @Test func thoughtSummariesAreNotPartOfTheAnswer() async throws {
        let stream = [
            GeminiStream.data(
                #"{"candidates":[{"content":{"role":"model","parts":[{"text":"hidden","thought":true},{"text":"shown"}]},"#
                    + #""finishReason":"STOP"}]}"#)
        ]
        let events = try await collect(gemini(MockTransport([ok(stream)])).respond(to: request()))
        let response = try #require(completed(events))
        #expect(response.message.text == "shown")
    }

    @Test func requestHasEndpointHeadersAndBody() async throws {
        let transport = MockTransport([ok(GeminiStream.text(["x"]))])
        let tool = ToolSpec(
            name: "read_note", description: "d",
            inputSchema: ["type": "object", "additionalProperties": false])
        _ = try await collect(gemini(transport).respond(to: request(tools: [tool])))

        let sent = try #require(transport.requests.first)
        #expect(
            sent.url.absoluteString
                == "https://generativelanguage.googleapis.com/v1beta/models/gemini-test:streamGenerateContent?alt=sse")
        // The key is in a header, never in the URL.
        #expect(sent.headers["x-goog-api-key"] == testKey)
        #expect(!sent.url.absoluteString.contains(testKey))
        let body = try #require(JSONValue.parse(sent.body))
        #expect(body["systemInstruction"]?["parts"]?.arrayValue?.first?["text"]?.stringValue == "System.")
        #expect(body["generationConfig"]?["maxOutputTokens"]?.intValue == 256)
        let content = try #require(body["contents"]?.arrayValue?.first)
        #expect(content["role"]?.stringValue == "user")
        #expect(content["parts"]?.arrayValue?.first?["text"]?.stringValue == "Hi")
        let declaration = try #require(body["tools"]?.arrayValue?.first?["functionDeclarations"]?.arrayValue?.first)
        #expect(declaration["name"]?.stringValue == "read_note")
        #expect(declaration["parametersJsonSchema"]?["type"]?.stringValue == "object")
    }

    @Test func functionCallBecomesAToolUse() async throws {
        let transport = MockTransport([ok(GeminiStream.functionCall(name: "read_note", args: #"{"path":"A.md"}"#))])
        let events = try await collect(gemini(transport).respond(to: request()))

        let response = try #require(completed(events))
        #expect(response.stopReason == .toolUse)
        let call = try #require(response.message.toolUses.first)
        #expect(call.name == "read_note")
        #expect(call.input["path"]?.stringValue == "A.md")
        #expect(events.contains(.toolUseStarted(id: call.id, name: "read_note")))
    }

    @Test func toolResultsAndSignaturesAreSentBack() async throws {
        let transport = MockTransport([
            ok(GeminiStream.functionCall(name: "read_note", args: #"{"path":"A.md"}"#, signature: "SIG123")),
            ok(GeminiStream.text(["done"])),
        ])
        let provider = gemini(transport)
        let events = try await collect(provider.respond(to: request()))
        let first = try #require(completed(events))
        let call = try #require(first.message.toolUses.first)

        let history = [
            AgentMessage(role: .user, text: "q"),
            AgentMessage(
                role: .assistant,
                content: [.text("Looking."), .toolUse(id: call.id, name: call.name, input: call.input)]),
            AgentMessage(
                role: .user,
                content: [.toolResult(toolUseID: call.id, content: "text", isError: false), .text("thanks")]),
            AgentMessage(role: .assistant, content: [.toolUse(id: "other", name: "list_tasks", input: .object([:]))]),
            AgentMessage(role: .user, content: [.toolResult(toolUseID: "other", content: "boom", isError: true)]),
        ]
        _ = try await collect(
            provider.respond(to: ProviderRequest(system: "", messages: history, tools: [], maxOutputTokens: 10)))

        let sentRequest = try #require(transport.requests.last)
        let body = try #require(JSONValue.parse(sentRequest.body))
        #expect(body["systemInstruction"] == nil)
        let contents = try #require(body["contents"]?.arrayValue)
        #expect(contents.map { $0["role"]?.stringValue } == ["user", "model", "user", "model", "user"])
        let modelParts = try #require(contents[1]["parts"]?.arrayValue)
        #expect(modelParts[0]["text"]?.stringValue == "Looking.")
        #expect(modelParts[1]["functionCall"]?["name"]?.stringValue == "read_note")
        #expect(modelParts[1]["functionCall"]?["args"]?["path"]?.stringValue == "A.md")
        #expect(modelParts[1]["thoughtSignature"]?.stringValue == "SIG123")
        let answer = try #require(contents[2]["parts"]?.arrayValue)
        #expect(answer[0]["functionResponse"]?["name"]?.stringValue == "read_note")
        #expect(answer[0]["functionResponse"]?["response"]?["output"]?.stringValue == "text")
        #expect(answer[1]["text"]?.stringValue == "thanks")
        #expect(contents[3]["parts"]?.arrayValue?.first?["thoughtSignature"] == nil)
        let failed = contents[4]["parts"]?.arrayValue?.first?["functionResponse"]
        #expect(failed?["name"]?.stringValue == "list_tasks")
        #expect(failed?["response"]?["error"]?.stringValue == "boom")
    }

    @Test func signaturesOfTheActiveTurnSurviveTheLimit() {
        let signatures = GeminiSignatures(limit: 3, hardLimit: 100)
        let request = ProviderRequest(
            system: "",
            messages: [
                AgentMessage(role: .user, text: "old question"),
                AgentMessage(role: .assistant, content: [.toolUse(id: "old", name: "t", input: .object([:]))]),
                AgentMessage(role: .user, text: "question"),
                AgentMessage(role: .assistant, content: [.toolUse(id: "a", name: "t", input: .object([:]))]),
                AgentMessage(role: .user, content: [.toolResult(toolUseID: "a", content: "x", isError: false)]),
                AgentMessage(role: .assistant, content: [.toolUse(id: "b", name: "t", input: .object([:]))]),
            ],
            tools: [], maxOutputTokens: 10)
        #expect(GeminiProvider.activeTurnCallIDs(request.messages) == ["a", "b"])

        signatures.remember("s-old", for: "old")
        signatures.remember("s-a", for: "a")
        signatures.remember("s-b", for: "b")
        _ = GeminiProvider.body(for: request, signatures: signatures)
        // Other conversations fill the memory far beyond the limit.
        for index in 0..<20 { signatures.remember("x", for: "other\(index)") }
        #expect(signatures.signature(for: "a") == "s-a")
        #expect(signatures.signature(for: "b") == "s-b")
        #expect(signatures.signature(for: "old") == nil)
        // The unprotected ones stay within the limit.
        #expect((0..<20).filter { signatures.signature(for: "other\($0)") != nil }.count <= 3)
    }

    @Test func finishReasonsMapToStopReasons() async throws {
        for (reason, expected) in [
            ("MAX_TOKENS", StopReason.maxTokens), ("SAFETY", .refusal), ("OTHER", .other("OTHER")),
        ] {
            let events = try await collect(
                gemini(MockTransport([ok(GeminiStream.text(["x"], finish: reason))])).respond(to: request()))
            let response = try #require(completed(events))
            #expect(response.stopReason == expected)
        }
    }

    @Test func blockedPromptIsARefusal() async throws {
        let stream = [
            GeminiStream.data(
                #"{"promptFeedback":{"blockReason":"SAFETY"},"usageMetadata":{"promptTokenCount":5}}"#)
        ]
        let events = try await collect(gemini(MockTransport([ok(stream)])).respond(to: request()))
        let response = try #require(completed(events))
        #expect(response.stopReason == .refusal)
        #expect(response.message.content.isEmpty)
    }
}

@Suite("Gemini provider: errors, endpoints, keys")
struct GeminiErrorTests {
    @Test func unauthorizedIsNotRetried() async {
        let transport = MockTransport([
            .response(status: 401, chunks: [GeminiStream.errorBody("UNAUTHENTICATED", 401, "API key not valid")])
        ])
        let sleeps = Sleeps()
        let error = await failure(gemini(transport, sleeps: sleeps))
        guard case .api(401, "UNAUTHENTICATED", "API key not valid", _)? = error else {
            Issue.record("unexpected \(String(describing: error))")
            return
        }
        #expect(transport.requests.count == 1)
        #expect(sleeps.all.isEmpty)
    }

    @Test func rateLimitWaitsForRetryAfterAndSucceeds() async throws {
        let transport = MockTransport([
            .response(
                status: 429, headers: ["Retry-After": "4"],
                chunks: [GeminiStream.errorBody("RESOURCE_EXHAUSTED", 429, "Quota")]),
            ok(GeminiStream.text(["fine"])),
        ])
        let sleeps = Sleeps()
        let events = try await collect(gemini(transport, sleeps: sleeps).respond(to: request()))
        #expect(sleeps.all == [4])
        let response = try #require(completed(events))
        #expect(response.message.text == "fine")
    }

    @Test func rateLimitGivesUpAfterTheAttempts() async {
        let body = GeminiStream.errorBody("RESOURCE_EXHAUSTED", 429, "Quota")
        let transport = MockTransport(Array(repeating: .response(status: 429, chunks: [body]), count: 5))
        let error = await failure(gemini(transport))
        guard case .api(429, _, _, _)? = error else {
            Issue.record("unexpected \(String(describing: error))")
            return
        }
        #expect(transport.requests.count == 3)
    }

    @Test func errorEventBeforeAnyContentIsRetriedButNotAfter() async throws {
        let transport = MockTransport([
            ok([GeminiStream.data(GeminiStream.errorBody("UNAVAILABLE", 503, "busy"))]),
            ok(GeminiStream.text(["fine"])),
        ])
        _ = try await collect(gemini(transport).respond(to: request()))
        #expect(transport.requests.count == 2)

        let late = MockTransport([
            ok([
                GeminiStream.data(#"{"candidates":[{"content":{"role":"model","parts":[{"text":"partial"}]}}]}"#),
                GeminiStream.data(GeminiStream.errorBody("UNAVAILABLE", 503, "boom")),
            ]), ok(GeminiStream.text(["again"])),
        ])
        let error = await failure(gemini(late))
        guard case .api? = error else {
            Issue.record("unexpected \(String(describing: error))")
            return
        }
        #expect(late.requests.count == 1)
    }

    @Test func truncatedStreamIsAnError() async {
        let stream = [
            GeminiStream.data(#"{"candidates":[{"content":{"role":"model","parts":[{"text":"Half of an"}]}}]}"#)
        ]
        let error = await failure(gemini(MockTransport([ok(stream)])))
        guard case .malformedResponse? = error else {
            Issue.record("unexpected \(String(describing: error))")
            return
        }
    }

    @Test func missingKeyStopsBeforeAnyRequest() async {
        let transport = MockTransport([ok(GeminiStream.text(["x"]))])
        #expect(await failure(gemini(transport, key: nil)) == .missingAPIKey)
        #expect(transport.requests.isEmpty)
    }

    @Test func keyIsNeverInErrors() async {
        let echoed = GeminiStream.errorBody("INVALID_ARGUMENT", 400, "bad key \(testKey)")
        let error = await failure(gemini(MockTransport([.response(status: 400, chunks: [echoed])])))
        let text = "\(String(describing: error)) \(error?.description ?? "")"
        #expect(!text.contains(testKey))
        #expect(text.contains("[redacted]"))
    }

    @Test func redirectIsNotFollowed() async {
        let transport = MockTransport([
            .response(status: 302, headers: ["Location": "https://evil.example/x"], chunks: [""]),
            ok(GeminiStream.text(["leak"])),
        ])
        let error = await failure(gemini(transport))
        guard case .api(302, _, _, _)? = error else {
            Issue.record("unexpected \(String(describing: error))")
            return
        }
        #expect(transport.requests.count == 1)
    }

    @Test func plainHTTPEndpointIsRefused() async {
        let transport = MockTransport([ok(GeminiStream.text(["x"]))])
        let error = await failure(gemini(transport, baseURL: URL(string: "http://example.com")!))
        #expect(error == .insecureEndpoint)
        #expect(transport.requests.isEmpty)
    }

    @Test(arguments: ["a/b", "a?b=c", "a#b", "../x", "a b"])
    func modelIDCannotEscapeThePath(model: String) async {
        let transport = MockTransport([ok(GeminiStream.text(["x"]))])
        let error = await failure(gemini(transport, model: model))
        #expect(error != nil)
        #expect(transport.requests.isEmpty)
    }
}

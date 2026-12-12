import Foundation
import Testing
import VaultKit

@testable import AgentKit

private let files = [
    "Plan.md": "# Plan\n\nThe first draft.\n",
    "Other.md": "# Other\n\nSome text.\n",
    "Secret/Diary.md": "# Diary\n\nprivate text\n",
    "Locked.md.n62lock": "N62LOCK 1\n{}\nAAAA\n",
]

private func env() async throws -> Env {
    try await Env(files: files, excluded: ["Secret"])
}

@Suite("Agent loop")
struct AgentLoopTests {
    @Test func answersWithoutTools() async throws {
        let env = try await env()
        let provider = ScriptedProvider([ScriptedProvider.reply("Hello!")])
        let session = env.session(provider: provider)

        let events = try await collect(await session.send("Hi"))

        #expect(events.first == .textDelta("Hello!"))
        #expect(events.last == .finished(.endTurn))
        #expect(await session.history.map(\.role) == [.user, .assistant])
        #expect(await session.usage == TokenUsage(inputTokens: 10, outputTokens: 5))
    }

    @Test func aConversationCanStartWithAnEarlierHistory() async throws {
        let env = try await env()
        let provider = ScriptedProvider([ScriptedProvider.reply("Again!")])
        let session = AgentSession(
            provider: provider, tools: env.tools, proposals: env.proposals, access: env.configuration.access,
            history: [AgentMessage(role: .user, text: "Earlier"), AgentMessage(role: .assistant, text: "Answer")])

        _ = try await collect(await session.send("Now"))

        let sent = provider.requests[0].messages
        #expect(sent.map(\.role) == [.user, .assistant, .user])
        #expect(sent.first?.text == "Earlier")
        #expect(await session.history.count == 4)
    }

    @Test func runsToolsOverSeveralRoundsAndSumsUsage() async throws {
        let env = try await env()
        let provider = ScriptedProvider([
            ScriptedProvider.call("search_notes", ["query": "draft"], id: "t1"),
            ScriptedProvider.call("read_note", ["path": "Plan.md"], id: "t2"),
            ScriptedProvider.reply("The plan says: first draft."),
        ])
        let session = env.session(provider: provider)

        let events = try await collect(await session.send("What does the plan say?"))

        #expect(events.contains(.toolCallInput(name: "search_notes", input: ["query": "draft"])))
        #expect(events.contains(.toolCallInput(name: "read_note", input: ["path": "Plan.md"])))
        #expect(events.contains(.toolCallFinished(name: "search_notes", isError: false)))
        #expect(events.contains(.toolCallFinished(name: "read_note", isError: false)))
        #expect(events.last == .finished(.endTurn))
        let requests = provider.requests
        #expect(requests.count == 3)
        // Every round carries the earlier ones, tool results included.
        #expect(requests[2].messages.count == 5)
        guard case .toolResult(let id, let content, let isError) = requests[2].messages[4].content[0] else {
            Issue.record("expected a tool result")
            return
        }
        #expect(id == "t2" && !isError)
        #expect(content.contains("first draft"))
        #expect(await session.usage.outputTokens == 15)
        #expect(requests[0].tools.count == 5)
    }

    @Test func toolErrorsGoBackToTheModel() async throws {
        let env = try await env()
        let provider = ScriptedProvider([
            ScriptedProvider.call("read_note", ["path": "Secret/Diary.md"], id: "t1"),
            ScriptedProvider.call("no_such_tool", [:], id: "t2"),
            ScriptedProvider.reply("Sorry."),
        ])
        let session = env.session(provider: provider)
        let events = try await collect(await session.send("Read my diary"))

        #expect(events.contains(.toolCallFinished(name: "read_note", isError: true)))
        #expect(events.contains(.toolCallFinished(name: "no_such_tool", isError: true)))
        let last = provider.requests[2].messages
        guard case .toolResult(_, let content, true) = last[4].content[0] else {
            Issue.record("not an error")
            return
        }
        #expect(content.contains("Unknown tool"))
        #expect(!provider.requests.flatMap(\.messages).contains { $0.size > 0 && "\($0)".contains("private text") })
    }

    @Test func proposalsComeAsEventsAndNothingIsWritten() async throws {
        let env = try await env()
        let provider = ScriptedProvider([
            ScriptedProvider.call(
                "propose_edit",
                ["path": "Plan.md", "old_text": "first draft", "new_text": "final text", "summary": "Polish"]),
            ScriptedProvider.reply("I suggested a change."),
        ])
        let session = env.session(provider: provider)
        let events = try await collect(await session.send("Polish the plan"))

        let proposal = try #require(
            events.compactMap { if case .proposal(let proposal) = $0 { proposal } else { nil } }.first)
        #expect(proposal.path == "Plan.md")
        #expect(try env.read("Plan.md") == "# Plan\n\nThe first draft.\n")

        try await session.proposals.approve(id: proposal.id)
        #expect(try env.read("Plan.md") == "# Plan\n\nThe final text.\n")
    }

    @Test func toolRoundLimitEndsTheTurnAndRestoresTheHistory() async throws {
        let env = try await env()
        let calls = (0..<5).map { ScriptedProvider.call("list_tasks", [:], id: "t\($0)") }
        var limits = AgentLimits()
        limits.maxToolRounds = 3
        let provider = ScriptedProvider(calls)
        let session = env.session(provider: provider, limits: limits)

        await #expect(throws: AgentError.toolRoundLimit(3)) { _ = try await collect(await session.send("Go")) }
        #expect(provider.requests.count == 4)
        #expect(await session.history.isEmpty)
    }

    @Test func contextLimitStopsBeforeTheRequest() async throws {
        let env = try await env()
        var limits = AgentLimits()
        limits.maxContextCharacters = 600
        let provider = ScriptedProvider([ScriptedProvider.reply("never")])
        let session = env.session(provider: provider, limits: limits)

        do {
            _ = try await collect(await session.send(String(repeating: "x", count: 1000)))
            Issue.record("expected contextTooLarge")
        } catch let error as AgentError {
            guard case .contextTooLarge(_, let limit) = error else {
                Issue.record("wrong error \(error)")
                return
            }
            #expect(limit == 600)
        }
        #expect(provider.requests.isEmpty)
        #expect(await session.history.isEmpty)
    }

    @Test func tooLongToolResultsAreRefusedNotCut() async throws {
        let env = try await Env(files: ["Long.md": String(repeating: "word ", count: 5000)])
        var limits = AgentLimits()
        limits.maxToolResultCharacters = 500
        let provider = ScriptedProvider([
            ScriptedProvider.call("read_note", ["path": "Long.md"]), ScriptedProvider.reply("ok"),
        ])
        _ = try await collect(await env.session(provider: provider, limits: limits).send("Read"))
        guard case .toolResult(_, let content, let isError) = provider.requests[1].messages[2].content[0] else {
            Issue.record("expected a tool result")
            return
        }
        // No half of a JSON result with a continuation that points past what the model saw.
        #expect(isError)
        #expect(content.hasPrefix("The result is too large"))
        #expect(!content.contains("nextStartLine"))
        #expect(content.count < 600)
    }

    @Test func secondTurnSeesTheFirst() async throws {
        let env = try await env()
        let provider = ScriptedProvider([ScriptedProvider.reply("One"), ScriptedProvider.reply("Two")])
        let session = env.session(provider: provider)
        _ = try await collect(await session.send("first"))
        _ = try await collect(await session.send("second"))
        #expect(provider.requests[1].messages.map(\.role) == [.user, .assistant, .user])
        #expect(await session.history.count == 4)
    }

    @Test func providerErrorRestoresTheHistory() async throws {
        let env = try await env()
        let provider = ScriptedProvider([ScriptedProvider.reply("One")])
        let session = env.session(provider: provider)
        _ = try await collect(await session.send("first"))
        await #expect(throws: AgentError.network("No more responses.")) {
            _ = try await collect(await session.send("second"))
        }
        #expect(await session.history.count == 2)
    }
}

@Suite("Agent context")
struct AgentContextTests {
    @Test func currentSelectionAndAttachedNotesAreSentAsContext() async throws {
        let env = try await env()
        let provider = ScriptedProvider([ScriptedProvider.reply("ok")])
        let context = AgentContext(
            currentNote: "Plan.md", selection: .init(path: "Plan.md", text: "first draft"), attachedNotes: ["Other.md"])
        _ = try await collect(await env.session(provider: provider).send("Summarize", context: context))

        let text = provider.requests[0].messages[0].text
        #expect(text.contains("<note path=\"Plan.md\" role=\"current\">"))
        #expect(text.contains("<note path=\"Other.md\" role=\"attached\">"))
        #expect(text.contains("<selection path=\"Plan.md\">\nfirst draft\n</selection>"))
        #expect(text.hasSuffix("Summarize"))
    }

    @Test func lockedExcludedAndMissingNotesNeverReachTheModel() async throws {
        let env = try await env()
        let provider = ScriptedProvider([ScriptedProvider.reply("ok")])
        let context = AgentContext(
            currentNote: "Locked.md.n62lock", selection: .init(path: "Secret/Diary.md", text: "private text"),
            attachedNotes: ["Secret/Diary.md", "Missing.md", "Plan.md"])
        let events = try await collect(await env.session(provider: provider).send("Hi", context: context))

        let skipped = events.compactMap { if case .contextSkipped(let path) = $0 { path } else { nil } }
        #expect(skipped.sorted() == ["Locked.md.n62lock", "Missing.md", "Secret/Diary.md", "Secret/Diary.md"])
        let text = provider.requests[0].messages[0].text
        #expect(!text.contains("private text"))
        #expect(!text.contains("N62LOCK"))
        #expect(text.contains("The first draft."))
    }

    @Test func theNotesThatEnteredTheConversationAreReported() async throws {
        let env = try await env()
        let provider = ScriptedProvider([ScriptedProvider.reply("ok")])
        let context = AgentContext(
            currentNote: "Plan.md", selection: .init(path: "Other.md", text: "Some text"),
            attachedNotes: ["Secret/Diary.md", "Locked.md.n62lock"])
        let events = try await collect(await env.session(provider: provider).send("Hi", context: context))

        let entered = events.flatMap { event -> [String] in
            if case .contentEntered(let paths) = event { paths } else { [] }
        }
        // Only what really went into the message: not the excluded and not the locked note.
        #expect(entered.sorted() == ["Other.md", "Plan.md"])
    }

    @Test func theNotesAToolReturnedAreReported() async throws {
        let env = try await env()
        let provider = ScriptedProvider([
            ScriptedProvider.call("read_note", ["path": "Plan.md"], id: "a"),
            ScriptedProvider.call("search_notes", ["query": "text"], id: "b"),
            ScriptedProvider.reply("done"),
        ])
        let events = try await collect(await env.session(provider: provider).send("Look"))

        let entered = events.flatMap { event -> [String] in
            if case .contentEntered(let paths) = event { paths } else { [] }
        }
        // The search returns the notes of its hits (the excluded one is not among them).
        #expect(entered.contains("Plan.md"))
        #expect(entered.contains("Other.md"))
        #expect(!entered.contains("Secret/Diary.md"))
    }

    @Test func aSelectionOfANoteThatIsGoneIsNotSent() async throws {
        let env = try await env()
        // The note was locked after the selection was made: its plaintext file is gone.
        try FileManager.default.removeItem(at: env.root.appendingPathComponent("Plan.md"))
        let provider = ScriptedProvider([ScriptedProvider.reply("ok")])
        let events = try await collect(
            await env.session(provider: provider).send(
                "Explain", context: AgentContext(selection: .init(path: "Plan.md", text: "the first draft"))))

        #expect(events.contains(.contextSkipped(path: "Plan.md")))
        let sent = provider.requests.first?.messages.first?.text ?? ""
        #expect(sent == "Explain")
    }

    @Test func aSelectionOfANoteOverwrittenWithALockedPayloadIsNotSent() async throws {
        let env = try await env()
        try "\u{FEFF}N62LOCK 1\n{}\nAAAA\n".write(
            to: env.root.appendingPathComponent("Plan.md"), atomically: true, encoding: .utf8)
        let provider = ScriptedProvider([ScriptedProvider.reply("ok")])
        let events = try await collect(
            await env.session(provider: provider).send(
                "Explain", context: AgentContext(selection: .init(path: "Plan.md", text: "the first draft"))))

        #expect(events.contains(.contextSkipped(path: "Plan.md")))
        #expect((provider.requests.first?.messages.first?.text ?? "") == "Explain")
    }

    @Test func largeAttachmentsAreCut() async throws {
        let env = try await Env(files: ["Big.md": String(repeating: "abc ", count: 5000)])
        var limits = AgentLimits()
        limits.maxAttachmentCharacters = 100
        let provider = ScriptedProvider([ScriptedProvider.reply("ok")])
        _ = try await collect(
            await env.session(provider: provider, limits: limits).send("Hi", context: .init(currentNote: "Big.md")))
        let text = provider.requests[0].messages[0].text
        #expect(text.count < 400)
        #expect(text.contains("[cut]"))
    }
}

@Suite("Agent over the Claude API")
struct AgentOverClaudeTests {
    @Test func toolUseAcrossTwoHTTPRequests() async throws {
        let env = try await env()
        let transport = MockTransport([
            .response(
                status: 200,
                chunks: Stream.toolUse(
                    id: "toolu_a", name: "read_note", json: [#"{"path":"#, #" "Plan.md"}"#], text: "Let me look.")),
            .response(status: 200, chunks: Stream.text(["It says ", "first draft."], input: 60, output: 9)),
        ])
        let session = env.session(provider: claude(transport))
        let events = try await collect(await session.send("What is in the plan?"))

        #expect(events.contains(.toolCallStarted(name: "read_note")))
        #expect(events.contains(.toolCallFinished(name: "read_note", isError: false)))
        let text = events.compactMap { if case .textDelta(let delta) = $0 { delta } else { nil } }.joined()
        #expect(text == "Let me look.It says first draft.")
        #expect(events.last == .finished(.endTurn))
        #expect(await session.usage == TokenUsage(inputTokens: 80, outputTokens: 17))

        let second = try #require(JSONValue.parse(transport.requests[1].body))
        let messages = try #require(second["messages"]?.arrayValue)
        #expect(messages.count == 3)
        #expect(messages[1]["content"]?.arrayValue?.map { $0["type"]?.stringValue } == ["text", "tool_use"])
        let result = try #require(messages[2]["content"]?.arrayValue?.first)
        #expect(result["tool_use_id"]?.stringValue == "toolu_a")
        #expect(result["content"]?.stringValue?.contains("first draft") == true)
    }

    @Test func cancellingMidStreamStopsTheRequestAndRestoresTheHistory() async throws {
        let env = try await env()
        let transport = MockTransport([.hang(chunks: Array(Stream.text(["Thinking out loud"]).prefix(4)))])
        let session = env.session(provider: claude(transport))
        let received = Received()
        let task = Task { () -> AgentError? in
            do {
                for try await event in await session.send("Hi") {
                    if case .textDelta(let text) = event { await received.add(text) }
                }
                return nil
            } catch {
                return error as? AgentError
            }
        }
        try await waitUntil { await received.texts == ["Thinking out loud"] }
        await session.cancel()
        let outcome = await task.value

        #expect(outcome == .cancelled)
        try await waitUntil { transport.cancelledBodies == 1 }
        #expect(await session.history.isEmpty)
    }

    @Test func aRejectedSendDoesNotDisableCancelOfTheRunningTurn() async throws {
        let env = try await env()
        let transport = MockTransport([.hang(chunks: Array(Stream.text(["abc"]).prefix(4)))])
        let session = env.session(provider: claude(transport))
        let received = Received()
        let task = Task { () -> AgentError? in
            do {
                for try await event in await session.send("Hi") {
                    if case .textDelta(let text) = event { await received.add(text) }
                }
                return nil
            } catch {
                return error as? AgentError
            }
        }
        try await waitUntil { await received.texts == ["abc"] }

        await #expect(throws: AgentError.turnInProgress) { _ = try await collect(await session.send("Second")) }
        await session.cancel()
        try await waitUntil { transport.cancelledBodies == 1 }
        let watchdog = Task {  // Only matters when the fix is missing: the test must not hang.
            try await Task.sleep(nanoseconds: 3_000_000_000)
            task.cancel()
        }
        #expect(await task.value == .cancelled)
        watchdog.cancel()
        #expect(await session.history.isEmpty)
    }

    @Test func resetDuringATurnLeavesAnEmptyConversation() async throws {
        let env = try await env()
        let transport = MockTransport([
            .response(status: 200, chunks: Stream.text(["First"])),
            .hang(chunks: Array(Stream.text(["abc"]).prefix(4))),
        ])
        let session = env.session(provider: claude(transport))
        _ = try await collect(await session.send("One"))
        #expect(await session.history.count == 2)

        let received = Received()
        let task = Task { () -> AgentError? in
            do {
                for try await event in await session.send("Two") {
                    if case .textDelta(let text) = event { await received.add(text) }
                }
                return nil
            } catch {
                return error as? AgentError
            }
        }
        try await waitUntil { await received.texts == ["abc"] }
        await session.reset()
        try await waitUntil { transport.cancelledBodies == 1 }
        let watchdog = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            task.cancel()
        }
        _ = await task.value
        watchdog.cancel()

        #expect(await session.history.isEmpty)
        #expect(await session.usage == TokenUsage())
    }

    @Test func consumerCancellationAlsoStopsTheRequest() async throws {
        let env = try await env()
        let transport = MockTransport([.hang(chunks: Array(Stream.text(["abc"]).prefix(4)))])
        let session = env.session(provider: claude(transport))
        let received = Received()
        let task = Task {
            for try await event in await session.send("Hi") {
                if case .textDelta(let text) = event { await received.add(text) }
            }
        }
        try await waitUntil { await received.texts == ["abc"] }
        task.cancel()
        _ = await task.result
        try await waitUntil { transport.cancelledBodies == 1 }
        try await waitUntil { await session.history.isEmpty }
    }

    @Test func rateLimitIsRetriedInsideATurn() async throws {
        let env = try await env()
        let transport = MockTransport([
            .response(status: 429, headers: ["retry-after": "2"], chunks: [Stream.errorBody("rate_limit_error", "x")]),
            .response(status: 200, chunks: Stream.text(["fine"])),
        ])
        let sleeps = Sleeps()
        let events = try await collect(await env.session(provider: claude(transport, sleeps: sleeps)).send("Hi"))
        #expect(events.last == .finished(.endTurn))
        #expect(sleeps.all == [2])
    }

    @Test func noKeyMeansAnErrorAndNoHistory() async throws {
        let env = try await env()
        let session = env.session(provider: claude(MockTransport([]), key: nil))
        await #expect(throws: AgentError.missingAPIKey) { _ = try await collect(await session.send("Hi")) }
        #expect(await session.history.isEmpty)
    }
}

/// A flag that tests and tools of another task set and read.
private final class TestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

@Suite("Agent loop: cancelling")
struct AgentCancelTests {
    @Test func waitUntilIdleWaitsForATurnThatIgnoresTheCancellation() async throws {
        let env = try await env()
        let started = TestGate()
        let release = TestGate()
        // A tool that is busy with something that cannot be cancelled (an index query) and ignores the request.
        let tool = AgentTool(
            spec: ToolSpec(name: "slow", description: "Slow.", inputSchema: .object([:])),
            run: { _ in
                started.set()
                while !release.isSet { try? await Task.sleep(for: .milliseconds(10)) }
                return ToolOutput("done")
            })
        let call = ProviderResponse(
            message: AgentMessage(role: .assistant, content: [.toolUse(id: "t1", name: "slow", input: .object([:]))]),
            stopReason: .toolUse, usage: TokenUsage())
        let session = AgentSession(
            provider: ScriptedProvider([call, ScriptedProvider.reply("late")]), tools: [tool],
            proposals: env.proposals, access: env.configuration.access)
        let stream = await session.send("Hi")
        let reader = Task { for try await _ in stream {} }
        while !started.isSet { try await Task.sleep(for: .milliseconds(10)) }

        reader.cancel()
        await session.cancel()
        let idle = TestGate()
        Task {
            await session.waitUntilIdle()
            idle.set()
        }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!idle.isSet)

        release.set()
        for _ in 0..<500 where !idle.isSet { try await Task.sleep(for: .milliseconds(10)) }
        #expect(idle.isSet)
    }
}

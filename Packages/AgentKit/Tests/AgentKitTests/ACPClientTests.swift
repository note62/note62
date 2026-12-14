import Foundation
import Testing
import VaultKit

@testable import AgentKit

private func sessionID(_ params: JSONValue) -> String { params["sessionId"]?.stringValue ?? "" }

@Suite("ACP handshake and session")
struct ACPHandshakeTests {
    @Test func initializeAdvertisesFileSystemAndNoTerminal() async throws {
        let rig = try await ACPHarness.make()
        let result = try await rig.client.initialize()

        #expect(result.protocolVersion == 1)
        #expect(result.agentInfo == ACPAgentInfo(name: "fake-agent", title: "Fake Agent", version: "0.1"))
        #expect(result.capabilities.mcpHTTP)
        #expect(!result.capabilities.mcpSSE)
        #expect(await rig.client.agent == result)

        let request = try #require(await rig.agent.requests("initialize").first)
        #expect(request["params"]?["protocolVersion"] == .int(1))
        let capabilities = try #require(request["params"]?["clientCapabilities"])
        #expect(capabilities["fs"]?["readTextFile"] == .bool(true))
        #expect(capabilities["fs"]?["writeTextFile"] == .bool(true))
        #expect(capabilities["terminal"] == .bool(false))
        #expect(request["params"]?["clientInfo"]?["name"]?.stringValue == "note62")
        await rig.client.shutdown()
    }

    @Test func initializeTwiceIsAnError() async throws {
        let rig = try await ACPHarness.make()
        _ = try await rig.client.initialize()
        await #expect(throws: ACPError.alreadyInitialized) { try await rig.client.initialize() }
        await rig.client.shutdown()
    }

    @Test func otherProtocolVersionIsRefused() async throws {
        let env = try await Env()
        let (clientTransport, agentTransport) = makePipePair()
        let agent = FakeAgent(transport: agentTransport, handler: scriptedAgent(protocolVersion: 2))
        await agent.start()
        let client = ACPClient(
            transport: clientTransport, access: env.configuration.access, proposals: env.proposals)
        await #expect(throws: ACPError.versionMismatch(agent: 2, client: 1)) { try await client.initialize() }
    }

    @Test func sessionsNeedInitialize() async throws {
        let rig = try await ACPHarness.make()
        await #expect(throws: ACPError.notInitialized) { try await rig.client.newSession() }
        await #expect(throws: ACPError.notInitialized) { try await rig.client.prompt(session: "x", [.text("hi")]) }
    }

    @Test func newSessionSendsTheVaultRootAndMCPServers() async throws {
        let rig = try await ACPHarness.make()
        _ = try await rig.client.initialize()
        let id = try await rig.client.newSession(mcpServers: [
            .stdio(name: "note62", command: "/usr/bin/note62-mcp", args: ["--stdio"], env: ["B": "2", "A": "1"]),
            .http(name: "web", url: "https://example.com/mcp", headers: ["X-Key": "k"]),
        ])
        #expect(id == "sess-1")

        let params = try #require(await rig.agent.requests("session/new").first?["params"])
        #expect(params["cwd"]?.stringValue == rig.env.vault.rootURL.standardizedFileURL.path)
        let servers = try #require(params["mcpServers"]?.arrayValue)
        #expect(
            servers[0]
                == [
                    "name": "note62", "command": "/usr/bin/note62-mcp", "args": ["--stdio"],
                    "env": [["name": "A", "value": "1"], ["name": "B", "value": "2"]],
                ])
        #expect(
            servers[1]
                == [
                    "type": "http", "name": "web", "url": "https://example.com/mcp",
                    "headers": [["name": "X-Key", "value": "k"]],
                ])
        await rig.client.shutdown()
    }

    @Test func unsupportedMCPTransportsAreNotSent() async throws {
        let rig = try await ACPHarness.make(mcpHTTP: false)
        _ = try await rig.client.initialize()
        await #expect(throws: ACPError.unsupported("MCP over HTTP")) {
            try await rig.client.newSession(mcpServers: [.http(name: "w", url: "https://example.com")])
        }
        await #expect(throws: ACPError.unsupported("MCP over SSE")) {
            try await rig.client.newSession(mcpServers: [.sse(name: "w", url: "https://example.com")])
        }
        #expect(await rig.agent.requests("session/new").isEmpty)
        await rig.client.shutdown()
    }

    @Test func agentErrorsReachTheCaller() async throws {
        let env = try await Env()
        let (clientTransport, agentTransport) = makePipePair()
        let agent = FakeAgent(
            transport: agentTransport,
            handler: { agent, _, id, _ in
                await agent.replyError(id, code: -32000, "Authentication required")
            })
        await agent.start()
        let client = ACPClient(transport: clientTransport, access: env.configuration.access, proposals: env.proposals)
        await #expect(throws: ACPError.rpc(code: -32000, message: "Authentication required")) {
            try await client.initialize()
        }
    }
}

@Suite("ACP prompt turn")
struct ACPPromptTests {
    @Test func promptStreamsUpdatesBeforeItReturns() async throws {
        let rig = try await ACPHarness.make { agent, method, id, params in
            guard method == "session/prompt" else { return }
            let session = sessionID(params)
            await agent.text(session, "Hel")
            await agent.text(session, "lo")
            await agent.update(
                session,
                [
                    "sessionUpdate": "plan",
                    "entries": [["content": "Read the note", "priority": "high", "status": "pending"]],
                ])
            await agent.update(
                session,
                [
                    "sessionUpdate": "tool_call", "toolCallId": "c1", "title": "Searching", "kind": "search",
                    "status": "pending",
                ])
            await agent.update(
                session,
                [
                    "sessionUpdate": "tool_call_update", "toolCallId": "c1", "status": "completed",
                    "content": [["type": "content", "content": ["type": "text", "text": "3 hits"]]],
                ])
            await agent.update(session, ["sessionUpdate": "usage_update", "used": 1])
            await agent.update(session, ["sessionUpdate": "from_the_future"])
            await agent.reply(id, ["stopReason": "end_turn"])
        }
        let session = try await rig.openSession()
        let reason = try await rig.client.prompt(
            session: session, [.text("Hi"), .resourceLink(uri: "file:///x.md", name: "x.md")])

        #expect(reason == .endTurn)
        // The response comes after the updates: every update is already in the stream.
        await eventually("all updates") { await rig.log.updates().count == 7 }
        let updates = await rig.log.updates()
        #expect(updates[0] == .agentMessageChunk(.text("Hel")))
        #expect(updates[1] == .agentMessageChunk(.text("lo")))
        guard case .plan(let entries) = updates[2] else { Issue.record("plan expected"); return }
        #expect(entries == [ACPPlanEntry(content: "Read the note", priority: "high", status: "pending")])
        guard case .toolCall(let call) = updates[3] else { Issue.record("tool call expected"); return }
        #expect(call.id == "c1" && call.title == "Searching" && call.kind == .search && call.status == .pending)
        guard case .toolCallUpdate(let change) = updates[4] else { Issue.record("tool update expected"); return }
        #expect(change.status == .completed && change.title == nil && change.content == [.text("3 hits")])
        #expect(updates[5] == .usage(AgentQuotaUpdate(context: AgentContextUsage(used: 1))))
        #expect(updates[6] == .other(kind: "from_the_future"))

        let prompt = try #require(await rig.agent.requests("session/prompt").first?["params"])
        #expect(prompt["sessionId"]?.stringValue == "sess-1")
        #expect(
            prompt["prompt"]
                == [
                    ["type": "text", "text": "Hi"],
                    ["type": "resource_link", "uri": "file:///x.md", "name": "x.md"],
                ])
        await rig.client.shutdown()
    }

    @Test func theEndOfATurnComesAfterItsUpdatesInTheStream() async throws {
        let rig = try await ACPHarness.make { agent, method, id, _ in
            guard method == "session/prompt" else { return }
            await agent.text("sess-1", "Hel")
            await agent.text("sess-1", "lo")
            await agent.reply(id, ["stopReason": "end_turn"])
        }
        let session = try await rig.openSession()
        _ = try await rig.client.prompt(session: session, [.text("Hi")])
        await eventually("the end of the turn") { await rig.log.turnEnds().count == 1 }
        let events = await rig.log.events
        let end = try #require(events.firstIndex { if case .turnEnded = $0 { true } else { false } })
        let updates = events.indices.filter { if case .update = events[$0] { true } else { false } }
        #expect(updates.count == 2)
        #expect(updates.allSatisfy { $0 < end })
        #expect(await rig.log.turnEnds() == [.endTurn])
        await rig.client.shutdown()
    }

    @Test func stopReasonsAreMapped() async throws {
        let reasons = Holder<[String]>()
        let rig = try await ACPHarness.make { agent, method, id, _ in
            guard method == "session/prompt" else { return }
            let next = (await reasons.value ?? []).first ?? "end_turn"
            await reasons.set(Array((await reasons.value ?? []).dropFirst()))
            await agent.reply(id, ["stopReason": .string(next)])
        }
        await reasons.set(["max_tokens", "max_turn_requests", "refusal", "cancelled", "new_reason"])
        let session = try await rig.openSession()
        var got: [ACPStopReason] = []
        for _ in 0..<5 { got.append(try await rig.client.prompt(session: session, [.text("x")])) }
        #expect(got == [.maxTokens, .maxTurnRequests, .refusal, .cancelled, .other("new_reason")])
        await rig.client.shutdown()
    }

    @Test func aSecondPromptWhileOneRunsIsRefused() async throws {
        let rig = try await ACPHarness.make { _, _, _, _ in
            // never answers
        }
        let session = try await rig.openSession()
        let first = Task { try await rig.client.prompt(session: session, [.text("one")]) }
        await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count == 1 }
        await #expect(throws: ACPError.promptInProgress) {
            try await rig.client.prompt(session: session, [.text("two")])
        }
        await rig.client.shutdown()
        _ = try? await first.value
    }

    @Test func promptForAnUnknownSessionFails() async throws {
        let rig = try await ACPHarness.make()
        _ = try await rig.client.initialize()
        await #expect(throws: ACPError.unknownSession("nope")) {
            try await rig.client.prompt(session: "nope", [.text("x")])
        }
        await rig.client.shutdown()
    }

    @Test func promptWithoutStopReasonIsMalformed() async throws {
        let rig = try await ACPHarness.make { agent, method, id, _ in
            if method == "session/prompt" { await agent.reply(id, [:]) }
        }
        let session = try await rig.openSession()
        do {
            _ = try await rig.client.prompt(session: session, [.text("x")])
            Issue.record("expected an error")
        } catch let error as ACPError {
            if case .malformed = error {} else { Issue.record("wrong error \(error)") }
        }
        await rig.client.shutdown()
    }
}

@Suite("ACP permissions")
struct ACPPermissionTests {
    private static let params: JSONValue = [
        "sessionId": "sess-1",
        "toolCall": ["toolCallId": "call-1", "title": "Delete everything", "kind": "delete"],
        "options": [
            ["optionId": "allow", "name": "Allow once", "kind": "allow_once"],
            ["optionId": "reject", "name": "Reject", "kind": "reject_once"],
        ],
    ]

    private func outcome(_ permissions: RecordingPermissions) async throws -> (JSONValue?, ACPHarness) {
        let answer = Holder<JSONValue>()
        let rig = try await ACPHarness.make(permissions: permissions) { agent, method, id, _ in
            guard method == "session/prompt" else { return }
            await answer.set(await agent.call("session/request_permission", Self.params))
            await agent.reply(id, ["stopReason": "end_turn"])
        }
        let session = try await rig.openSession()
        _ = try await rig.client.prompt(session: session, [.text("go")])
        return (await answer.value?["result"]?["outcome"], rig)
    }

    @Test func theChoiceOfTheUserIsPassedToTheAgent() async throws {
        let permissions = RecordingPermissions { _ in .selected(optionID: "allow") }
        let (outcome, rig) = try await outcome(permissions)
        #expect(outcome == ["outcome": "selected", "optionId": "allow"])

        let request = try #require(permissions.requests.first)
        #expect(request.sessionID == "sess-1")
        #expect(request.toolCall.id == "call-1" && request.toolCall.title == "Delete everything")
        #expect(request.toolCall.kind == .delete)
        #expect(
            request.options == [
                ACPPermissionOption(id: "allow", name: "Allow once", kind: .allowOnce),
                ACPPermissionOption(id: "reject", name: "Reject", kind: .rejectOnce),
            ])
        await rig.client.shutdown()
    }

    @Test func aChoiceThatWasNotOfferedIsNotApproval() async throws {
        let (outcome, rig) = try await outcome(RecordingPermissions { _ in .selected(optionID: "allow-everything") })
        #expect(outcome == ["outcome": "cancelled"])
        await rig.client.shutdown()
    }

    @Test func aClosedQuestionIsCancelled() async throws {
        let (outcome, rig) = try await outcome(RecordingPermissions { _ in .cancelled })
        #expect(outcome == ["outcome": "cancelled"])
        await rig.client.shutdown()
    }

    @Test func theDefaultHandlerDenies() async throws {
        let env = try await Env()
        let (clientTransport, agentTransport) = makePipePair()
        let agent = FakeAgent(transport: agentTransport, handler: scriptedAgent())
        await agent.start()
        let client = ACPClient(transport: clientTransport, access: env.configuration.access, proposals: env.proposals)
        _ = try await client.initialize()
        _ = try await client.newSession()
        let response = await agent.call("session/request_permission", Self.params)
        #expect(response["result"]?["outcome"] == ["outcome": "cancelled"])
        await client.shutdown()
    }

    @Test func requestsWithoutOptionsOrForUnknownSessionsAreInvalid() async throws {
        let rig = try await ACPHarness.make()
        _ = try await rig.openSession()
        let noOptions = await rig.agent.call(
            "session/request_permission", ["sessionId": "sess-1", "toolCall": ["toolCallId": "c"], "options": []])
        #expect(noOptions["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        let unknown = await rig.agent.call(
            "session/request_permission",
            [
                "sessionId": "other", "toolCall": ["toolCallId": "c"],
                "options": [["optionId": "a", "name": "A", "kind": "allow_once"]],
            ])
        #expect(unknown["error"]?["code"]?.intValue == ACPErrorCode.invalidParams)
        await rig.client.shutdown()
    }
}

@Suite("ACP cancellation and failures")
struct ACPFailureTests {
    @Test func cancellingThePromptCancelsThePermissionQuestionAndEndsTheTurn() async throws {
        let answer = Holder<JSONValue>()
        let rig = try await ACPHarness.make(permissions: .silent) { agent, method, id, _ in
            guard method == "session/prompt" else { return }
            await answer.set(
                await agent.call(
                    "session/request_permission",
                    [
                        "sessionId": "sess-1", "toolCall": ["toolCallId": "c"],
                        "options": [["optionId": "a", "name": "Allow", "kind": "allow_once"]],
                    ]))
            await agent.reply(id, ["stopReason": "cancelled"])
        }
        let session = try await rig.openSession()
        let turn = Task { try await rig.client.prompt(session: session, [.text("go")]) }
        await eventually("question asked") { rig.permissions.requests.count == 1 }

        turn.cancel()
        #expect(try await turn.value == .cancelled)

        #expect(await rig.agent.requests("session/cancel").count == 1)
        #expect(await rig.agent.requests("session/cancel").first?["params"]?["sessionId"]?.stringValue == "sess-1")
        #expect(await answer.value?["result"]?["outcome"] == ["outcome": "cancelled"])
        await rig.client.shutdown()
    }

    @Test func anUnresponsiveAgentDoesNotHoldTheCancelledPromptForever() async throws {
        let rig = try await ACPHarness.make(
            cancelGrace: .milliseconds(100), other: { _, _, _, _ in }, configure: { $0.endsUnresponsiveAgent = false })
        let session = try await rig.openSession()
        let turn = Task { try await rig.client.prompt(session: session, [.text("go")]) }
        await eventually("prompt at the agent") { await rig.agent.requests("session/prompt").count == 1 }
        turn.cancel()
        #expect(try await turn.value == .cancelled)
        await eventually("cancel at the agent") { await rig.agent.requests("session/cancel").count == 1 }
        // The session is usable again.
        let second = Task { try await rig.client.prompt(session: session, [.text("again")]) }
        await eventually("second prompt") { await rig.agent.requests("session/prompt").count == 2 }
        second.cancel()
        _ = try? await second.value
        await rig.client.shutdown()
    }

    @Test func aCrashFailsThePromptAndEndsTheEvents() async throws {
        let rig = try await ACPHarness.make { agent, method, _, _ in
            if method == "session/prompt" { await agent.crash() }
        }
        let session = try await rig.openSession()
        do {
            _ = try await rig.client.prompt(session: session, [.text("go")])
            Issue.record("expected a disconnect")
        } catch let error as ACPError {
            if case .disconnected = error {} else { Issue.record("wrong error \(error)") }
        }
        await eventually("disconnected event") { await rig.log.disconnection() != nil }
        await #expect(throws: ACPError.self) { try await rig.client.newSession() }
    }

    @Test func aCrashWhileAskingForPermissionReleasesTheQuestion() async throws {
        let rig = try await ACPHarness.make(permissions: .silent) { agent, method, _, _ in
            guard method == "session/prompt" else { return }
            _ = await agent.call(
                "session/request_permission",
                [
                    "sessionId": "sess-1", "toolCall": ["toolCallId": "c"],
                    "options": [["optionId": "a", "name": "Allow", "kind": "allow_once"]],
                ])
        }
        let session = try await rig.openSession()
        let turn = Task { try await rig.client.prompt(session: session, [.text("go")]) }
        await eventually("question asked") { rig.permissions.requests.count == 1 }
        await rig.agent.crash()
        do {
            _ = try await turn.value
            Issue.record("expected a disconnect")
        } catch is ACPError {}
        await eventually("disconnected event") { await rig.log.disconnection() != nil }
    }

    @Test func malformedMessagesAreAnsweredAndTheConnectionSurvives() async throws {
        let rig = try await ACPHarness.make { agent, method, id, _ in
            if method == "session/prompt" { await agent.reply(id, ["stopReason": "end_turn"]) }
        }
        let session = try await rig.openSession()

        await rig.agent.sendRaw("{this is not json")
        await rig.agent.sendRaw("[1, 2, 3]")
        await rig.agent.sendRaw("42")
        await rig.agent.sendRaw(#"{"id": 7, "method": "fs/read_text_file", "params": {}}"#)
        await rig.agent.sendRaw(#"{"jsonrpc": "2.0", "id": 8, "method": 5}"#)
        await rig.agent.sendRaw(#"{"jsonrpc": "2.0", "id": {"a": 1}, "method": "fs/read_text_file"}"#)
        await rig.agent.sendRaw(
            #"{"jsonrpc": "2.0", "id": 9, "method": "terminal/create", "params": {"command": "ls"}}"#)
        await rig.agent.sendRaw(#"{"jsonrpc": "2.0", "id": 10, "method": "fs/read_text_file", "params": {}}"#)
        await rig.agent.sendRaw(
            #"{"jsonrpc": "2.0", "id": 11, "method": "fs/read_text_file", "params": {"sessionId": "nope", "path": "/x"}}"#
        )
        await rig.agent.sendRaw(#"{"jsonrpc": "2.0", "method": "session/update", "params": {"sessionId": "sess-1"}}"#)
        await rig.agent.sendRaw(#"{"jsonrpc": "2.0", "id": 500, "result": {}}"#)
        await rig.agent.sendRaw(#"{"jsonrpc": "2.0", "method": "extension/unknown", "params": {}}"#)

        await eventually("error responses") { await rig.agent.responses().count == 9 }
        let errors = await rig.agent.responses().map { response in
            (response["id"], response["error"]?["code"]?.intValue)
        }
        #expect(errors[0].1 == ACPErrorCode.parseError && errors[0].0 == .null)
        #expect(errors[1].1 == ACPErrorCode.invalidRequest)
        #expect(errors[2].1 == ACPErrorCode.invalidRequest)
        #expect(errors[3] == (.int(7), ACPErrorCode.invalidRequest))
        #expect(errors[4] == (.int(8), ACPErrorCode.invalidRequest))
        #expect(errors[5].1 == ACPErrorCode.invalidRequest)
        // Well-formed requests are answered concurrently, so their answers come in any order.
        let answered = Dictionary(errors[6...].map { ($0.0, $0.1) }, uniquingKeysWith: { first, _ in first })
        #expect(answered.count == 3)
        // The client has not advertised terminals.
        #expect(answered[.int(9)] == ACPErrorCode.methodNotFound)
        #expect(answered[.int(10)] == ACPErrorCode.invalidParams)
        #expect(answered[.int(11)] == ACPErrorCode.invalidParams)

        await eventually("diagnostics") { await rig.log.diagnostics().count >= 3 }
        // Still working.
        #expect(try await rig.client.prompt(session: session, [.text("hi")]) == .endTurn)
        await rig.client.shutdown()
    }
}

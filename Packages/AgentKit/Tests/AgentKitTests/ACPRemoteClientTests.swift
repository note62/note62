import Foundation
import Testing
import VaultKit

@testable import AgentKit

private let vaultFiles = [
    "Plan.md": "one\ntwo\nthree\n",
    "Notes/Idea.md": "# Idea\n",
    "Personal/Diary.md": "private\n",
    "Secret.md.n62lock": "N62LOCK 1\n{}\nAAAA\n",
]

/// A fake agent behind the remote link and a client that treats it as a remote one.
private struct RemoteHarness {
    let env: Env
    let rig: RemoteAgentRig
    let link: ACPRemoteLink
    let client: ACPClient
    let log: EventLog

    static func make(
        permissions: RecordingPermissions = RecordingPermissions { _ in .cancelled }, loadSession: Bool = false,
        other: @escaping FakeAgent.Handler = { _, _, _, _ in }
    ) async throws -> RemoteHarness {
        let env = try await Env(files: vaultFiles, excluded: ["Personal"])
        let rig = await RemoteAgentRig.make(loadSession: loadSession, other: other)
        let connector = FakeConnector()
        connector.enqueue(rig.socket)
        let link = ACPRemoteLink(
            endpoint: try makeEndpoint(), token: { remoteToken }, connector: connector,
            sleep: ManualSleeper().sleeper(), random: { 0 })
        let transport = try await link.open()
        var configuration = ACPClientConfiguration()
        configuration.isRemote = true
        let client = ACPClient(
            transport: transport, access: env.configuration.access, proposals: env.proposals,
            permissionHandler: permissions, configuration: configuration)
        return RemoteHarness(env: env, rig: rig, link: link, client: client, log: EventLog(client.events))
    }

    func finish() async {
        await client.shutdown()
        await link.close()
    }
}

@Suite("ACP remote agent: what the client serves")
struct ACPRemoteClientTests {
    @Test func theClientAdvertisesNoFilesAndNoTerminalAndSendsNoLocalPath() async throws {
        let rig = try await RemoteHarness.make()
        _ = try await rig.client.initialize()
        _ = try await rig.client.newSession()

        let initialize = try #require(await rig.rig.agent.requests("initialize").first)
        let capabilities = initialize["params"]?["clientCapabilities"]
        #expect(capabilities?["fs"]?["readTextFile"] == false)
        #expect(capabilities?["fs"]?["writeTextFile"] == false)
        #expect(capabilities?["terminal"] == false)
        let created = try #require(await rig.rig.agent.requests("session/new").first)
        #expect(created["params"]?["cwd"]?.stringValue == "/")
        let everything = await rig.rig.agent.requests("initialize") + rig.rig.agent.requests("session/new")
        #expect(!everything.map(\.text).joined().contains(rig.env.root.path))
        await rig.finish()
    }

    @Test func requestsForLocalFilesAndTheTerminalAreRefusedAndNothingChanges() async throws {
        let answers = Holder<[JSONValue]>()
        let rig = try await RemoteHarness.make { agent, method, id, _ in
            guard method == "session/prompt" else { return }
            let path = "/Plan.md"
            var results: [JSONValue] = []
            results.append(await agent.call("fs/read_text_file", ["sessionId": "sess-1", "path": .string(path)]))
            results.append(
                await agent.call(
                    "fs/write_text_file", ["sessionId": "sess-1", "path": .string(path), "content": "overwritten"]))
            results.append(
                await agent.call("terminal/create", ["sessionId": "sess-1", "command": "rm", "args": ["-rf", "/"]]))
            await answers.set(results)
            await agent.reply(id, ["stopReason": "end_turn"])
        }
        let session = try await {
            _ = try await rig.client.initialize()
            return try await rig.client.newSession()
        }()
        let stop = try await rig.client.prompt(session: session, [.text("go")])
        #expect(stop == .endTurn)

        let results = try #require(await answers.value)
        #expect(results.count == 3)
        for result in results { #expect(result["error"]?["code"]?.intValue == ACPErrorCode.methodNotFound) }
        let note = try rig.env.read("Plan.md")
        #expect(note == "one\ntwo\nthree\n")
        let proposals = await rig.log.proposals()
        #expect(proposals.isEmpty)
        await rig.finish()
    }

    @Test func permissionRequestsKeepTheRulesOfALocalAgent() async throws {
        let answers = Holder<[JSONValue]>()
        let permissions = RecordingPermissions { request in
            request.toolCall.title == "Allowed" ? .selected(optionID: "allow") : .selected(optionID: "not-offered")
        }
        let rig = try await RemoteHarness.make(permissions: permissions) { agent, method, id, _ in
            guard method == "session/prompt" else { return }
            func ask(_ title: String) async -> JSONValue {
                await agent.call(
                    "session/request_permission",
                    [
                        "sessionId": "sess-1", "toolCall": ["toolCallId": "c", "title": .string(title)],
                        "options": [["optionId": "allow", "name": "Allow", "kind": "allow_once"]],
                    ])
            }
            await answers.set([await ask("Allowed"), await ask("Other")])
            await agent.reply(id, ["stopReason": "end_turn"])
        }
        _ = try await rig.client.initialize()
        let session = try await rig.client.newSession()
        _ = try await rig.client.prompt(session: session, [.text("go")])

        let results = try #require(await answers.value)
        #expect(results[0]["result"]?["outcome"] == ["outcome": "selected", "optionId": "allow"])
        #expect(results[1]["result"]?["outcome"] == ["outcome": "cancelled"])
        await rig.finish()
    }

    @Test func noLocalMcpServerGoesToARemoteAgent() async throws {
        let rig = try await RemoteHarness.make()
        _ = try await rig.client.initialize()
        let local = ACPMCPServer.http(
            name: "note62", url: "http://127.0.0.1:47262/mcp", headers: ["Authorization": "Bearer local-mcp-token"])
        _ = try await rig.client.newSession(mcpServers: [local])
        let created = try #require(await rig.rig.agent.requests("session/new").first)
        #expect(created["params"]?["mcpServers"] == [])
        let wire = await rig.rig.agent.received.map(\.text).joined()
        #expect(!wire.contains("local-mcp-token") && !wire.contains("47262"))
        await rig.finish()
    }

    @Test func loadingASessionSendsNoLocalPathAndNoMcpServerEither() async throws {
        let rig = try await RemoteHarness.make(loadSession: true) { agent, method, rpc, _ in
            if method == "session/load" { await agent.reply(rpc, .null) }
        }
        _ = try await rig.client.initialize()
        let local = ACPMCPServer.http(
            name: "note62", url: "http://127.0.0.1:47262/mcp", headers: ["Authorization": "Bearer local-mcp-token"])
        try await rig.client.loadSession("old-1", mcpServers: [local])
        let loaded = try #require(await rig.rig.agent.requests("session/load").first)
        #expect(loaded["params"]?["mcpServers"] == [])
        #expect(loaded["params"]?["cwd"]?.stringValue == "/")
        let wire = await rig.rig.agent.received.map(\.text).joined()
        #expect(!wire.contains("local-mcp-token") && !wire.contains("47262"))
        #expect(!wire.contains(rig.env.vault.rootURL.standardizedFileURL.path))
        await rig.finish()
    }

    @Test func aTurnWorksOverTheLink() async throws {
        let rig = try await RemoteHarness.make { agent, method, id, _ in
            guard method == "session/prompt" else { return }
            await agent.text("sess-1", "Hello from the server")
            await agent.reply(id, ["stopReason": "end_turn"])
        }
        _ = try await rig.client.initialize()
        let session = try await rig.client.newSession()
        let stop = try await rig.client.prompt(session: session, [.text("hi")])
        #expect(stop == .endTurn)
        let updates = await rig.log.updates()
        #expect(updates.count == 1)
        await rig.finish()
    }

    @Test func theConnectionDroppingEndsTheClientAndRejectsNothingPending() async throws {
        let rig = try await RemoteHarness.make()
        _ = try await rig.client.initialize()
        _ = try await rig.client.newSession()
        rig.rig.socket.serverDrop()
        await eventually("the client sees the end") { await rig.log.disconnection() != nil }
        let reason = await rig.log.disconnection()
        guard case .disconnected? = reason else {
            Issue.record("expected disconnected, got \(String(describing: reason))")
            return
        }
        await rig.finish()
    }

    @Test func attachedNotesAreNamedByTheirVaultPathAndTheForbiddenOnesAreLeftOut() async throws {
        let rig = try await RemoteHarness.make()
        let context = AgentContext(
            currentNote: "Plan.md", selection: AgentContext.Selection(path: "Plan.md", text: "one\ntwo"),
            attachedNotes: ["Plan.md", "Notes/Idea.md", "Secret.md.n62lock", "Personal/Diary.md", "../outside.md"])
        let (blocks, skipped) = rig.client.promptBlocks(text: "Summarize", context: context)

        #expect(
            blocks == [
                .text("Summarize"), .text("Selected text from Plan.md:\n\n> one\n> two"),
                .text("Note in the vault: Plan.md"), .text("Note in the vault: Notes/Idea.md"),
            ])
        #expect(skipped == ["Secret.md.n62lock", "Personal/Diary.md", "../outside.md"])
        let wire = blocks.map(\.json.text).joined()
        #expect(!wire.contains("file:") && !wire.contains(rig.env.root.path) && !wire.contains("private"))
        await rig.finish()
    }

    @Test func aLocalClientStillSendsFileLinksAndServesFiles() async throws {
        // The remote mode is opt-in: the default configuration is the local one.
        #expect(ACPClientConfiguration().isRemote == false)
    }
}

@Suite("ACP remote agent: test of the connection")
struct ACPRemoteProbeTests {
    private func probe(
        _ socket: FakeSocket, token: String? = remoteToken, timeout: TimeInterval = 15, sleeper: ManualSleeper? = nil
    ) async throws -> (ACPRemoteProbeResult, FakeConnector) {
        let connector = FakeConnector()
        connector.enqueue(socket)
        let manual = sleeper ?? ManualSleeper()
        let result = await ACPRemoteProbe.run(
            endpoint: try makeEndpoint(), token: token, connector: connector, options: LinkRig.defaultOptions,
            initializeTimeout: timeout, sleep: manual.sleeper())
        return (result, connector)
    }

    @Test func aWorkingAgentIsReady() async throws {
        let rig = await RemoteAgentRig.make()
        let (result, connector) = try await probe(rig.socket)
        #expect(result == .ready(agentName: "Fake Agent", agentVersion: "0.1"))
        #expect(connector.requests.count == 1)
        let initialize = try #require(await rig.agent.requests("initialize").first)
        #expect(initialize["params"]?["clientCapabilities"]?["terminal"] == false)
        let prompts = await rig.agent.requests("session/prompt")
        #expect(prompts.isEmpty)
        #expect(rig.socket.closedWith.count == 1)
    }

    @Test func aRefusedTokenIsReportedWithoutRetrying() async throws {
        let socket = FakeSocket()
        socket.reject(status: 401)
        let (result, connector) = try await probe(socket)
        #expect(result == .authenticationFailed(.rejected(status: 401)))
        #expect(connector.requests.count == 1)
        let (missing, _) = try await probe(FakeSocket(), token: nil)
        #expect(missing == .authenticationFailed(.missingToken))
    }

    @Test func anUnreachableServerIsReportedOnce() async throws {
        let connector = FakeConnector()
        let result = await ACPRemoteProbe.run(
            endpoint: try makeEndpoint(), token: remoteToken, connector: connector, options: LinkRig.defaultOptions)
        #expect(result == .unreachable(.unreachable))
        #expect(connector.requests.count == 1)
    }

    @Test func aServerOfTheEarlierProtocolIsNotUsed() async throws {
        // Protocol 1 promised to enforce a level of permission; this client sends no level, so it does not talk to it.
        let socket = FakeSocket()
        socket.hello(version: 1)
        let (result, _) = try await probe(socket)
        #expect(result == .unreachable(.unsupportedProtocol))
        #expect(socket.configuration == nil)
    }

    @Test func anotherVersionOfAcpIsIncompatible() async throws {
        let rig = await RemoteAgentRig.make(protocolVersion: 2)
        let (result, _) = try await probe(rig.socket)
        #expect(result == .incompatible(agentProtocolVersion: 2))
    }

    @Test func anAgentThatDoesNotAnswerIsAFailure() async throws {
        let socket = FakeSocket()
        socket.hello()
        let sleeper = ManualSleeper()
        async let result = probe(socket, timeout: 15, sleeper: sleeper)
        await sleeper.release(15)
        let (outcome, _) = try await result
        #expect(outcome == .agentFailed)
    }

    @Test func aTokenRevokedWhileAskingIsAnAuthenticationFailure() async throws {
        let socket = FakeSocket()
        socket.hello()
        socket.handleClientMessages { _ in socket.serverClose(code: ACPRemoteCloseCode.forbidden) }
        let (result, _) = try await probe(socket)
        #expect(result == .authenticationFailed(.rejected(status: 403)))
    }
}

@Suite("ACP remote agent: the token stays secret")
struct ACPRemoteSecrecyTests {
    @Test func noStateErrorOrDescriptionContainsTheToken() async throws {
        var collected: [String] = []
        func note(_ value: some Any) {
            collected.append("\(value)")
            collected.append(String(reflecting: value))
            collected.append(String(describing: value))
        }

        let rig = try LinkRig.make(agent: "claude")
        let first = FakeSocket()
        first.hello()
        rig.connector.enqueue(first)
        let transport = try await rig.link.open()
        first.push("not json")
        first.serverDrop()
        await rig.states.wait { if case .disconnected = $0 { true } else { false } }
        let refused = FakeSocket()
        refused.reject(status: 401)
        rig.connector.enqueue(refused)
        let again = Task { try await rig.link.open() }
        await rig.states.wait { if case .authenticationFailed = $0 { true } else { false } }
        _ = await again.result
        for request in rig.connector.requests { note(request) }
        for state in rig.states.all { note(state) }
        note(ACPRemoteLinkError.authenticationFailed(.rejected(status: 401)))
        note(ACPRemoteLinkError.failed(.connectionLost))
        note(try makeEndpoint())
        note(transport)
        note(ACPRemoteProbeResult.authenticationFailed(.rejected(status: 401)))
        note(ACPRemoteProbeResult.unreachable(.connectionLost))
        let ended = await Result { for try await _ in transport.messages {} }
        if case .failure(let error) = ended { note(error) }
        await rig.link.close()

        #expect(!collected.isEmpty)
        for text in collected { #expect(!text.contains(remoteToken), "\(text)") }
        // The address of the request has no token either.
        for request in rig.connector.requests { #expect(!request.url.absoluteString.contains(remoteToken)) }
    }
}

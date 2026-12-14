import AgentKit
import Foundation
import Testing

@testable import Note62dKit

#if canImport(Darwin)

/// The client of the app (`ACPRemoteLink` of AgentKit, with the real URLSession WebSocket) against the real server
/// (`Note62dKit`), in one process over the loopback: the connection, a question, a revoked token and a conflict of a
/// write. The agent is the small script of the tests; no model is asked anything.
private final class Conversation: @unchecked Sendable {
    let transport: ACPRemoteTransport
    private var iterator: AsyncThrowingStream<Data, any Error>.AsyncIterator
    private var nextID = 1

    init(_ transport: ACPRemoteTransport) {
        self.transport = transport
        iterator = transport.messages.makeAsyncIterator()
    }

    /// Sends a request and reads until its response; the texts of the agent that came before are returned too.
    @discardableResult
    func request(
        _ method: String, _ params: String = "{}"
    ) async throws -> (result: AgentKit.JSONValue?, texts: [String]) {
        let id = nextID
        nextID += 1
        try await transport.send(Data(#"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#.utf8))
        var texts: [String] = []
        while let line = try await iterator.next() {
            guard let message = AgentKit.JSONValue.parse(line) else { continue }
            if let text = message["params"]?["update"]?["content"]?["text"]?.stringValue { texts.append(text) }
            if message["id"]?.intValue == id { return (message["result"], texts) }
        }
        return (nil, texts)
    }

    /// `initialize` and `session/new`.
    func open() async throws {
        try await request("initialize", #"{"protocolVersion":1}"#)
        try await request("session/new", #"{"cwd":"/","mcpServers":[]}"#)
    }

    /// A prompt for the fake agent; the text of its answer.
    func prompt(_ text: String) async throws -> String {
        let result = try await request(
            "session/prompt", #"{"sessionId":"s1","prompt":[{"type":"text","text":"\#(text)"}]}"#)
        return result.texts.joined()
    }
}

private func makeLink(
    port: Int, secret: String = acpWriteSecret, permission: ACPRemotePermission = .write
) throws -> ACPRemoteLink {
    let endpoint = try ACPRemoteEndpoint(address: "ws://localhost:\(port)/.note62d/acp")
    return ACPRemoteLink(
        endpoint: endpoint, token: { secret }, policy: { ACPRemotePolicy(permission: permission) },
        connector: URLSessionACPRemoteSocketConnector())
}

/// Waits for the first state of the link that `matches`.
private func wait(
    for link: ACPRemoteLink, _ matches: @escaping @Sendable (ACPRemoteState) -> Bool
) async -> ACPRemoteState? {
    for await state in link.states where matches(state) { return state }
    return nil
}

@Suite struct ACPRemoteLinkIntegrationTests {
    @Test(.timeLimit(.minutes(1))) func theClientConnectsAndTheAgentAnswersAQuestion() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            let link = try makeLink(port: port)
            let transport = try await link.open()
            #expect(transport.serverInfo.enforcesPermission && transport.serverInfo.enforcesExcludedFolders)
            let conversation = Conversation(transport)
            try await conversation.open()
            // The agent works on the copy of the vault the server made for this connection.
            let files = try await conversation.prompt("list")
            #expect(files.contains("Plán.md") && files.contains("Ostatní.md"))
            let note = try await conversation.prompt("cat Ostatní.md")
            #expect(note.contains("Žlutoučký kůň"))
            let state = await link.state
            #expect(state == .connected)
            await transport.close()
            await link.close()
            try await env.sessionsEnded()
        }
    }

    @Test(.timeLimit(.minutes(1))) func aTokenTheServerDoesNotKnowIsRefusedAndNotTriedAgain() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            let link = try makeLink(port: port, secret: "wrong-secret-0123456789abcdef")
            let failure = await #expect(throws: ACPRemoteLinkError.self) { try await link.open() }
            #expect(failure == .authenticationFailed(.rejected(status: 401)))
            let state = await link.state
            #expect(state == .authenticationFailed(.rejected(status: 401)))
            await link.close()
        }
    }

    @Test(.timeLimit(.minutes(1))) func aTokenRevokedWhileConnectedEndsTheConnectionAndIsNotTriedAgain() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
            "tokens-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = folder.appendingPathComponent("tokens.json")
        var hooks = NoteServer.Hooks()
        hooks.registryInterval = 0.05
        hooks.acpRecheck = .milliseconds(100)
        let env = try await Env.withAgent(adjust: { $0.tokenStore = store.path }, hooks: hooks)
        let secret = try TokenCommands.add(
            NewToken(name: "revocable", permission: "write", scopes: ["acp"]), store: TokenStore(path: store.path),
            configuration: env.server.configuration)
        try await env.live { port in
            let link = try makeLink(port: port, secret: secret)
            let transport = try await link.open()
            let conversation = Conversation(transport)
            try await conversation.open()
            try TokenCommands.revoke(name: "revocable", store: TokenStore(path: store.path))
            let refused = await wait(for: link) { if case .authenticationFailed = $0 { true } else { false } }
            #expect(refused == .authenticationFailed(.rejected(status: 401)))
            // The agent was ended with the connection, and the link does not try again with a token that is gone.
            try await env.sessionsEnded()
            let state = await link.state
            #expect(state == .authenticationFailed(.rejected(status: 401)))
            await link.close()
        }
    }

    @Test(.timeLimit(.minutes(1))) func aConflictOfAWriteIsToldAtTheEndOfTheTurnAndTheCopyIsSaved() async throws {
        let env = try await Env.withAgent()
        let root = env.root
        try await env.live { port in
            let link = try makeLink(port: port)
            let transport = try await link.open()
            let conversation = Conversation(transport)
            try await conversation.open()
            // Another client changes the note after the server made the copy the agent works on.
            try "# Plán\n\nsomebody else\n".write(
                to: root.appendingPathComponent("Plán.md"), atomically: false, encoding: .utf8)
            _ = try await conversation.prompt("write Plán.md the agent changed it")
            var conflicts = transport.conflicts.makeAsyncIterator()
            let conflict = try #require(await conflicts.next())
            #expect(conflict.path == "Plán.md")
            let copy = try #require(conflict.copy)
            #expect(copy.hasPrefix("Plán (konflikt fake ") && copy.hasSuffix(").md"))
            // The vault keeps the other client's text; the copy of the agent comes when the session ends.
            let current = vaultFiles(root)["Plán.md"].flatMap { String(data: $0, encoding: .utf8) }
            #expect(current?.contains("somebody else") == true)
            #expect(vaultFiles(root)[copy] == nil)
            await transport.close()
            await link.close()
            try await env.sessionsEnded()
            let saved = vaultFiles(root)[copy].flatMap { String(data: $0, encoding: .utf8) }
            #expect(saved?.contains("the agent changed it") == true)
        }
    }
}

#endif

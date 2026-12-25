import AgentKit
import Foundation
import IndexKit
import MCPKit
import Testing
import VaultKit

@testable import SharedUI

private typealias JSONValue = MCPKit.JSONValue

@MainActor
@Suite(.serialized) struct McpServerModelTests {
    private let scratch = TestDefaults("note62-mcp-tests")
    private var defaults: UserDefaults { scratch.defaults }

    /// A free port: the system picks one, the probe server gives it back.
    private func freePort() throws -> UInt16 {
        let probe = LocalMCPServer(token: "probe", port: 0)
        let port = try probe.start()
        probe.stop()
        return port
    }

    private func makeModel(store: InMemoryMCPTokenStore = InMemoryMCPTokenStore()) throws -> McpServerModel {
        defaults.set(Int(try freePort()), forKey: McpServerModel.portKey)
        return McpServerModel(store: store, defaults: defaults)
    }

    private func post(
        _ model: McpServerModel, _ method: String, _ params: [String: JSONValue] = [:], token: String?
    ) async throws -> (status: Int, json: JSONValue?) {
        let url = try #require(model.serverDescription?.url ?? URL(string: "http://127.0.0.1:\(model.port)/mcp"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        var params = params
        params["_meta"] = [
            "io.modelcontextprotocol/protocolVersion": "2026-07-28",
            "io.modelcontextprotocol/clientCapabilities": [:],
        ]
        let message: JSONValue = ["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": .object(params)]
        request.httpBody = message.serialized()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, JSONValue.parse(data))
    }

    private func call(
        _ model: McpServerModel, _ tool: String, _ arguments: [String: JSONValue], token: String
    ) async throws -> JSONValue? {
        let reply = try await post(
            model, "tools/call", ["name": .string(tool), "arguments": .object(arguments)], token: token)
        #expect(reply.status == 200)
        return reply.json?["result"]
    }

    // MARK: Switching

    @Test func isOffUntilTheUserTurnsItOn() throws {
        let model = try makeModel()
        model.startIfEnabled()
        #expect(model.state == .off)
        #expect(model.serverDescription == nil)
        #expect(model.token == nil)
        #expect(model.clientConfiguration(for: .claudeCode) == nil)
    }

    @Test func turningOnStartsOnTheLoopbackAndKeepsTheTokenInTheStore() throws {
        let store = InMemoryMCPTokenStore()
        let model = try makeModel(store: store)
        model.setEnabled(true)
        guard case .running(let port) = model.state else {
            Issue.record("not running: \(model.state)")
            return
        }
        #expect(port == model.port)
        let token = try #require(model.token)
        #expect(store.token() == token)
        let description = try #require(model.serverDescription)
        #expect(description.url.absoluteString == "http://127.0.0.1:\(port)/mcp")
        #expect(description.token == token)
        // The setting survives a restart of the app, and so does the token.
        let again = McpServerModel(store: store, defaults: defaults)
        #expect(again.isEnabled)
        #expect(again.port == port)
        model.setEnabled(false)
        again.startIfEnabled()
        #expect(again.token == token)
        again.setEnabled(false)
    }

    @Test func turningOffClosesThePort() async throws {
        let model = try makeModel()
        model.setEnabled(true)
        let token = try #require(model.token)
        #expect(try await post(model, "ping", token: token).status == 503)
        model.setEnabled(false)
        #expect(model.state == .off)
        #expect(model.serverDescription == nil)
        try await Task.sleep(for: .milliseconds(500))
        var refused = false
        do { _ = try await post(model, "ping", token: token) } catch { refused = true }
        #expect(refused)
    }

    @Test func aTakenPortFailsWithoutCrashing() throws {
        let holder = LocalMCPServer(token: "x", port: 0)
        let port = try holder.start()
        defer { holder.stop() }
        defaults.set(Int(port), forKey: McpServerModel.portKey)
        let model = McpServerModel(store: InMemoryMCPTokenStore(), defaults: defaults)
        model.setEnabled(true)
        guard case .failed(.cannotListen(let failedPort, _)) = model.state else {
            Issue.record("expected failure, got \(model.state)")
            return
        }
        #expect(failedPort == port)
        #expect(model.serverDescription == nil)
        // Another port in the settings: the switch is still on, so the server starts there.
        let free = try freePort()
        #expect(model.setPort(free))
        #expect(model.state == .running(port: free))
        #expect(model.serverDescription != nil)
        model.setEnabled(false)
    }

    @Test func aTokenThatCannotBeStoredKeepsTheServerOff() throws {
        struct Broken: MCPTokenStore {
            func token() throws -> String? { nil }
            func setToken(_ token: String) throws { throw MCPTokenStoreError(message: "no keychain") }
            func removeToken() throws {}
        }
        defaults.set(Int(try freePort()), forKey: McpServerModel.portKey)
        let model = McpServerModel(store: Broken(), defaults: defaults)
        model.setEnabled(true)
        #expect(model.state == .failed(.tokenStore("no keychain")))
        #expect(model.serverDescription == nil)
    }

    @Test func aRenamedExcludedFolderStaysHiddenFromTheServer() async throws {
        let folder = try TempFolder()
        try folder.write("Private/Note.md", "# Synthetic\n")
        let session = VaultSession(
            vault: try Vault.open(at: folder.url), watcherBackend: .polling(interval: 0.1),
            indexLocation: .directory(folder.url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)),
            dayNotifications: NotificationCenter(), preferences: defaults)
        await session.start()
        await session.waitForIndex()
        defer { session.stop() }
        let settings = AgentSettingsModel(
            store: UserDefaultsAgentSettingsStore(defaults: defaults), secrets: InMemorySecretStore())
        _ = settings.addExcludedFolder("Private", for: session.vault.id)
        let model = try makeModel()
        model.follow(settings)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let owner = NSObject()
        model.attach(session: session, owner: owner)
        let token = try #require(model.token)

        let preview = try await session.planRefactor(.rename(path: "Private", name: "Hidden"))
        _ = try await session.applyRefactor(preview)
        try await Task.sleep(for: .milliseconds(200))

        let answer = try await call(model, "read_note", ["path": "Hidden/Note.md"], token: token)
        #expect(answer?["isError"]?.boolValue == true)
    }

    @Test func portsBelowTheUserRangeAreRefused() throws {
        let model = try makeModel()
        let before = model.port
        #expect(!model.setPort(80))
        #expect(model.port == before)
        let next = try freePort()
        #expect(model.setPort(next))
        #expect(model.port == next)
        #expect(defaults.integer(forKey: McpServerModel.portKey) == Int(next))
    }

    // MARK: Token

    @Test func aNewTokenLocksOutTheOldOne() async throws {
        let store = InMemoryMCPTokenStore()
        let model = try makeModel(store: store)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let old = try #require(model.token)
        model.regenerateToken()
        let new = try #require(model.token)
        #expect(new != old)
        #expect(store.token() == new)
        #expect(model.serverDescription?.token == new)
        #expect(try await post(model, "ping", token: old).status == 401)
        #expect(try await post(model, "ping", token: new).status == 503)
    }

    @Test func theScreenTextHidesTheTokenAndTheCopiedTextHasIt() throws {
        let model = try makeModel()
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let token = try #require(model.token)
        for client in MCPServerDescription.Client.allCases {
            let copied = try #require(model.clientConfiguration(for: client))
            let shown = try #require(model.clientConfiguration(for: client, revealToken: false))
            #expect(copied.contains(token))
            #expect(!shown.contains(token))
            #expect(shown.contains(McpServerModel.hiddenToken))
        }
    }

    // MARK: The vault

    @Test func theServerWorksOnTheLiveIndexOfTheOpenVault() async throws {
        let folder = try TempFolder()
        try folder.write("Zahrada.md", "# Zahrada\n\nTulipány na jaře.\n")
        try folder.write("Soukrome/Denik.md", "# Deník\n\nTulipány tajně.\n")
        let session = try await makeIndexedSession(folder)
        let model = try makeModel()
        model.excludedFolders = { _ in ["Soukrome"] }
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let token = try #require(model.token)
        let owner = NSObject()

        // No window serves a vault yet.
        #expect(try await post(model, "tools/list", token: token).status == 503)
        model.attach(session: session, owner: owner)
        #expect(model.servedVaultName == session.vault.name)

        let found = try await call(model, "search_notes", ["query": "tulipany"], token: token)
        let paths = found?["structuredContent"]?["items"]?.arrayValue?.compactMap { $0["path"]?.stringValue }
        #expect(paths == ["Zahrada.md"])
        let hidden = try await call(model, "read_note", ["path": "Soukrome/Denik.md"], token: token)
        #expect(hidden?["isError"] == true)

        // A note that appears later is found through the index the app keeps current, with no restart.
        try folder.write("Nova.md", "# Nova\n\nTulipány znovu.\n")
        let indexer = try #require(session.indexer)
        _ = try await indexer.sync()
        let again = try await call(model, "search_notes", ["query": "tulipany"], token: token)
        let all = again?["structuredContent"]?["items"]?.arrayValue?.compactMap { $0["path"]?.stringValue } ?? []
        #expect(Set(all) == ["Zahrada.md", "Nova.md"])

        model.detach(owner: owner)
        #expect(model.servedVaultName == nil)
        #expect(try await post(model, "tools/list", token: token).status == 503)
        session.stop()
    }

    @Test func aWindowWithoutAVaultOnlyReleasesTheServerItHeld() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        let model = try makeModel()
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let first = NSObject()
        let second = NSObject()
        model.attach(session: session, owner: first)
        model.attach(session: nil, owner: second)
        #expect(model.servedVaultName == session.vault.name)
        model.attach(session: nil, owner: first)
        #expect(model.servedVaultName == nil)
        session.stop()
    }

    @Test func aBackgroundWindowWhoseIndexOpensLateDoesNotTakeTheServer() async throws {
        let folderA = try TempFolder()
        try folderA.write("A.md", "# A\n")
        let folderB = try TempFolder()
        try folderB.write("B.md", "# B\n")
        let sessionA = try await makeIndexedSession(folderA)
        let sessionB = try await makeIndexedSession(folderB)
        let model = try makeModel()
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let front = NSObject()
        let back = NSObject()
        model.attach(session: sessionB, owner: front)
        #expect(model.servedVaultName == sessionB.vault.name)
        // The window in the background gets its index: it does not replace the front one...
        model.attach(session: sessionA, owner: back, isForeground: false)
        #expect(model.servedVaultName == sessionB.vault.name)
        // ...until it comes to the front.
        model.attach(session: sessionA, owner: back)
        #expect(model.servedVaultName == sessionA.vault.name)
        sessionA.stop()
        sessionB.stop()
    }

    // MARK: Windows, excluded folders and ACP

    private struct RawReply {
        var status: Int
        var session: String?
        var json: JSONValue?
    }

    private func rawPost(
        _ model: McpServerModel, _ message: JSONValue, token: String, session: String? = nil
    ) async throws -> RawReply {
        let url = try #require(model.serverDescription?.url)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = message.serialized()
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let session { request.setValue(session, forHTTPHeaderField: "Mcp-Session-Id") }
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        return RawReply(
            status: http?.statusCode ?? 0, session: http?.value(forHTTPHeaderField: "Mcp-Session-Id"),
            json: JSONValue.parse(data))
    }

    @Test func aWindowComingToTheFrontDoesNotEndTheSessionsOfTheClients() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        let model = try makeModel()
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let token = try #require(model.token)
        let owner = NSObject()
        model.attach(session: session, owner: owner)

        let initialize: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": [
                "protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"],
            ],
        ]
        let opened = try await rawPost(model, initialize, token: token)
        let id = try #require(opened.session)

        // The window is activated again (and another window without a vault is too): same vault, nothing changes.
        model.attach(session: session, owner: owner)
        model.attach(session: nil, owner: NSObject())
        let list = try await rawPost(
            model, ["jsonrpc": "2.0", "id": 2, "method": "tools/list"], token: token, session: id)
        #expect(list.status == 200, "the client lost its session")
        session.stop()
    }

    @Test func theServerFollowsTheSearchByMeaningBeingSwitchedOff() async throws {
        let folder = try TempFolder()
        try folder.write("Bike.md", "# Bike\n\nReplace the chain and the brakes.\n")
        let session = try await makeIndexedSession(folder)
        let embedder = SearchTopicEmbedder()
        let index = try #require(session.index)
        try await IndexEnricher(vault: session.vault, index: index, embedder: embedder, extractor: nil).run()
        session.enrichment = .system
        session.embedder = embedder
        let model = try makeModel()
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let token = try #require(model.token)
        model.attach(session: session, owner: NSObject())
        let query: [String: JSONValue] = ["query": "bicycle repair", "mode": "semantic"]
        #expect(try await call(model, "search_notes", query, token: token)?["isError"] == false)

        // Switched off: the running server drops the model at once, with no restart of the window.
        session.setEnrichment(.none)
        try await Task.sleep(for: .milliseconds(300))
        #expect(try await call(model, "search_notes", query, token: token)?["isError"] == true)
        session.stop()
    }

    @Test func theServerUsesTheFoldersExcludedInTheAgentSettings() async throws {
        let folder = try TempFolder()
        try folder.write("Zahrada.md", "# Zahrada\n\nTulipány na jaře.\n")
        try folder.write("Soukrome/Denik.md", "# Deník\n\nTulipány tajně.\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        settings.addExcludedFolder("Soukrome")
        let model = try makeModel()
        model.follow(settings)
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let token = try #require(model.token)
        model.attach(session: session, owner: NSObject())

        func paths() async throws -> [String] {
            let found = try await call(model, "search_notes", ["query": "tulipany"], token: token)
            return found?["structuredContent"]?["items"]?.arrayValue?.compactMap { $0["path"]?.stringValue } ?? []
        }
        #expect(try await paths() == ["Zahrada.md"])

        // Taking the folder off the list shows it to the running server without a restart, and putting it
        // back hides it again.
        settings.removeExcludedFolder("Soukrome")
        try await Task.sleep(for: .milliseconds(200))
        #expect(Set(try await paths()) == ["Zahrada.md", "Soukrome/Denik.md"])
        settings.addExcludedFolder("Soukrome")
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await paths() == ["Zahrada.md"])
        session.stop()
    }

    /// The token an agent was given in `session/new`.
    private func agentToken(_ servers: [ACPMCPServer]) throws -> String {
        guard case .http(_, _, let headers)? = servers.first, let header = headers["Authorization"] else {
            throw TestError.noServer
        }
        return String(header.dropFirst("Bearer ".count))
    }

    private enum TestError: Error { case noServer }

    @Test func eachAgentKeepsReachingItsOwnVaultWhateverWindowIsInFront() async throws {
        let folderA = try TempFolder()
        try folderA.write("A.md", "# A\n")
        let folderB = try TempFolder()
        try folderB.write("B.md", "# B\n")
        let sessionA = try await makeIndexedSession(folderA)
        let sessionB = try await makeIndexedSession(folderB)
        let model = try makeModel()
        var http = ACPAgentCapabilities()
        http.mcpHTTP = true

        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let ownerA = NSObject()
        let ownerB = NSObject()
        model.attach(session: sessionA, owner: ownerA)
        let main = try #require(model.token)
        let serversA = model.acpServers(for: sessionA, capabilities: http)
        let serversB = model.acpServers(for: sessionB, capabilities: http)
        let tokenA = try agentToken(serversA)
        let tokenB = try agentToken(serversB)
        #expect(Set([main, tokenA, tokenB]).count == 3)
        #expect(model.acpServers(for: sessionA, capabilities: http) == serversA)
        #expect(model.acpServers(for: sessionA, capabilities: ACPAgentCapabilities()).isEmpty)

        func names(_ token: String) async throws -> [String] {
            let reply = try await call(model, "list_notes", [:], token: token)
            let items = reply?["structuredContent"]?["items"]?.arrayValue ?? []
            return items.compactMap { $0["path"]?.stringValue }
        }
        // The window of vault B comes to the front: the shared token follows it, the agents do not.
        model.attach(session: sessionB, owner: ownerB)
        #expect(try await names(main) == ["B.md"])
        #expect(try await names(tokenA) == ["A.md"])
        #expect(try await names(tokenB) == ["B.md"])
        model.attach(session: sessionA, owner: ownerA)
        #expect(try await names(main) == ["A.md"])
        #expect(try await names(tokenB) == ["B.md"])

        sessionB.stop()
        sessionA.stop()
    }
}

extension McpServerModelTests {
    private func agentTokens(_ model: McpServerModel, _ sessions: [VaultSession]) throws -> [String] {
        var http = ACPAgentCapabilities()
        http.mcpHTTP = true
        return try sessions.map { try agentToken(model.acpServers(for: $0, capabilities: http)) }
    }

    private func status(_ model: McpServerModel, token: String) async throws -> Int {
        try await post(model, "tools/list", token: token).status
    }

    @Test func theTokenOfAnAgentEndsWithItsVault() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        let model = try makeModel()
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        let owner = NSObject()
        model.attach(session: session, owner: owner)
        let token = try #require(try agentTokens(model, [session]).first)
        #expect(try await status(model, token: token) == 200)
        // The window that serves the endpoint is not the one that closes: stopping the vault is enough.
        session.stop()
        model.detach(owner: NSObject())
        #expect(try await status(model, token: token) == 401)
    }

    @Test func anAgentWithoutHTTPGetsTheBridgeWithTheTokenOfItsVault() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        let model = try makeModel()
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())

        // No bridge in this build: such an agent gets nothing, as before.
        #expect(model.acpServers(for: session, capabilities: ACPAgentCapabilities()).isEmpty)

        model.bridgeExecutable = URL(fileURLWithPath: "/bundle/note62-mcp-bridge")
        let servers = model.acpServers(for: session, capabilities: ACPAgentCapabilities())
        guard case .stdio(let name, let command, let args, let env)? = servers.first, servers.count == 1 else {
            throw TestError.noServer
        }
        #expect(name == "note62")
        #expect(command == "/bundle/note62-mcp-bridge")
        // The token is in the environment, never in the arguments (a process list shows those).
        #expect(args.isEmpty)
        let token = try #require(env[McpServerModel.bridgeTokenVariable])
        #expect(env[McpServerModel.bridgeURLVariable]?.hasSuffix("/mcp") == true)
        #expect(token != model.token)
        #expect(try await status(model, token: token) == 200)

        // An agent that does speak HTTP keeps getting HTTP; the switch for external programs changes nothing (#909).
        var http = ACPAgentCapabilities()
        http.mcpHTTP = true
        guard case .http? = model.acpServers(for: session, capabilities: http).first else { throw TestError.noServer }
        model.setEnabled(false)
        #expect(model.acpServers(for: session, capabilities: ACPAgentCapabilities()) == servers)
        session.stop()
    }

    @Test func aRevokedScopeIsRefusedAndTheNextSessionGetsANewToken() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        let model = try makeModel()
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())
        let first = try #require(try agentTokens(model, [session]).first)
        model.revokeScope(for: session)
        #expect(try await status(model, token: first) == 401)
        let second = try #require(try agentTokens(model, [session]).first)
        #expect(second != first)
        #expect(try await status(model, token: second) == 200)
        session.stop()
    }

    @Test func newTokensEndTheTokensOfTheAgents() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "# A\n")
        let session = try await makeIndexedSession(folder)
        let model = try makeModel()
        model.setEnabled(true)
        defer { model.setEnabled(false) }
        model.attach(session: session, owner: NSObject())
        let beforeRegenerate = try #require(try agentTokens(model, [session]).first)
        model.regenerateToken()
        #expect(try await status(model, token: beforeRegenerate) == 401)
        let beforeRestart = try #require(try agentTokens(model, [session]).first)
        #expect(beforeRestart != beforeRegenerate)
        // The server moves to another port: it restarts, the tokens of the agents end.
        let oldPort = model.port
        model.setPort(try freePort())
        #expect(model.port != oldPort)
        let afterRestart = try #require(try agentTokens(model, [session]).first)
        #expect(afterRestart != beforeRestart)
        #expect(try await status(model, token: beforeRestart) == 401)
        #expect(try await status(model, token: afterRestart) == 200)
        session.stop()
    }
}

import Foundation
import Testing

@testable import AgentKit
@testable import SharedUI

private let token = "tok-SECRET-0123456789"
private let address = "wss://agents.example.com/v/main/.note62d/acp"

/// A socket that says what the test scripted: nothing else comes from the network.
private final class ScriptedSocket: ACPRemoteSocket, @unchecked Sendable {
    private let frames: AsyncThrowingStream<ACPRemoteFrame, any Error>
    private let continuation: AsyncThrowingStream<ACPRemoteFrame, any Error>.Continuation
    private let lock = NSLock()
    private var iterator: AsyncThrowingStream<ACPRemoteFrame, any Error>.AsyncIterator
    private var onSend: (@Sendable (String) -> Void)?
    private var sent: [String] = []

    init() {
        let (stream, continuation) = AsyncThrowingStream<ACPRemoteFrame, any Error>.makeStream()
        frames = stream
        self.continuation = continuation
        iterator = stream.makeAsyncIterator()
    }

    func push(_ text: String) { continuation.yield(.text(text)) }
    func fail(_ error: ACPRemoteSocketError) { continuation.finish(throwing: error) }
    func answer(_ handler: @escaping @Sendable (String) -> Void) { lock.withLock { onSend = handler } }

    func receive() async throws -> ACPRemoteFrame {
        var local = lock.withLock { iterator }
        defer { lock.withLock { iterator = local } }
        guard let frame = try await local.next() else { throw ACPRemoteSocketError.failed }
        return frame
    }

    func send(_ text: String) async throws {
        let handler = lock.withLock { () -> (@Sendable (String) -> Void)? in
            sent.append(text)
            return onSend
        }
        handler?(text)
    }

    var sentMessages: [String] { lock.withLock { sent } }
    func ping() async throws {}
    func close(code: Int) { continuation.finish(throwing: ACPRemoteSocketError.failed) }
}

private final class ScriptedConnector: ACPRemoteSocketConnector, @unchecked Sendable {
    private let lock = NSLock()
    private var sockets: [ScriptedSocket]
    private var seen: [ACPRemoteRequest] = []

    init(_ sockets: [ScriptedSocket] = []) { self.sockets = sockets }

    var requests: [ACPRemoteRequest] { lock.withLock { seen } }

    func connect(_ request: ACPRemoteRequest, maxMessageBytes: Int) async throws -> any ACPRemoteSocket {
        let socket = lock.withLock { () -> ScriptedSocket? in
            seen.append(request)
            return sockets.isEmpty ? nil : sockets.removeFirst()
        }
        guard let socket else { throw ACPRemoteSocketError.failed }
        return socket
    }
}

/// A server that says hello and answers `initialize` with the given version of ACP.
private func workingServer(version: Int = 1) -> ScriptedSocket {
    let socket = ScriptedSocket()
    socket.push("{\"event\":\"hello\",\"protocol\":1,\"permissions\":true,\"excludedFolders\":true}")
    socket.answer { text in
        guard let message = JSONValue.parse(Data(text.utf8)), message["method"]?.stringValue == "initialize",
            let id = message["id"]
        else { return }
        let result: JSONValue = [
            "protocolVersion": .int(version), "agentInfo": ["name": "claude", "title": "Claude", "version": "1.2"],
        ]
        socket.push(JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).text)
    }
    return socket
}

@MainActor
@Suite struct RemoteAgentSettingsTests {
    private func model(
        _ store: MemoryAgentSettingsStore = MemoryAgentSettingsStore(),
        secrets: any SecretStore = InMemorySecretStore()
    ) -> AgentSettingsModel {
        AgentSettingsModel(store: store, secrets: secrets)
    }

    @Test func addsAnAgentWithANormalizedAddressAndAName() async throws {
        let model = model()
        let id = try await model.addRemoteAgent(
            name: "  ", address: " https://agents.example.com/acp ", agentID: "claude")
        let agent = try #require(model.remoteAgent(id))
        #expect(agent.address == "wss://agents.example.com/acp")
        #expect(agent.name == "agents.example.com")
        #expect(agent.agentID == "claude")
        #expect(agent.endpoint?.url.absoluteString == "wss://agents.example.com/acp")
        let second = try await model.addRemoteAgent(name: "Home", address: address)
        #expect(second != id)
        #expect(model.settings.remoteAgents.map(\.name) == ["agents.example.com", "Home"])
    }

    @Test func theIDsAreUniqueAndNeverReused() async throws {
        let model = model()
        var seen = Set<String>()
        for _ in 0..<5 {
            let id = try await model.addRemoteAgent(name: "x", address: address)
            #expect(id.hasPrefix("remote-") && seen.insert(id).inserted)
            await model.removeRemoteAgent(id)
        }
    }

    @Test func anInvalidAddressAddsNothingAndSaysWhy() async throws {
        let model = model()
        await #expect(throws: ACPRemoteAddressError.insecure) {
            try await model.addRemoteAgent(name: "x", address: "ws://example.com")
        }
        await #expect(throws: ACPRemoteAddressError.hasQuery) {
            try await model.addRemoteAgent(name: "x", address: "wss://example.com/acp?token=abc")
        }
        await #expect(throws: ACPRemoteAddressError.empty) { try await model.addRemoteAgent(name: "x", address: "") }
        #expect(model.settings.remoteAgents.isEmpty)
        let local = try ACPRemoteEndpoint(address: "ws://localhost:9000/acp")
        let valid = AgentSettingsModel.validateRemoteAddress("ws://localhost:9000/acp")
        let refused = AgentSettingsModel.validateRemoteAddress("ws://example.com")
        #expect(valid == .success(local))
        #expect(refused == .failure(.insecure))
        let errors: [ACPRemoteAddressError] = [
            .empty, .malformed, .insecure, .hasCredentials, .hasQuery, .hasFragment, .missingHost, .invalidAgentID,
        ]
        for error in errors { #expect(!RemoteAgentText.address(error).isEmpty) }
    }

    @Test func updatingKeepsTheOldValuesWhenTheNewOnesAreInvalid() async throws {
        let model = model()
        let id = try await model.addRemoteAgent(name: "Home", address: address)
        await #expect(throws: ACPRemoteAddressError.insecure) {
            try await model.updateRemoteAgent(id, name: "Home 2", address: "ws://example.com", agentID: nil)
        }
        #expect(model.remoteAgent(id)?.name == "Home")
        try await model.updateRemoteAgent(id, name: "Work", address: "wss://other.example.com/acp", agentID: "codex")
        let expected = RemoteACPAgentSetting(
            id: id, name: "Work", address: "wss://other.example.com/acp", agentID: "codex")
        #expect(model.remoteAgent(id) == expected)
    }

    @Test func theTokenLivesOnlyInTheSecretStoreAndIsBoundToTheOrigin() async throws {
        let secrets = InMemorySecretStore()
        let store = MemoryAgentSettingsStore()
        let model = model(store, secrets: secrets)
        let id = try await model.addRemoteAgent(name: "Home", address: address)
        let saved = await model.saveRemoteToken("  \(token)\n", agent: id)
        #expect(saved)
        #expect(model.hasRemoteToken(agent: id))
        let stored = try #require(await secrets.secret(for: model.remoteTokenAccount(agent: id)))
        #expect(stored.contains("agents.example.com:443"))

        // Not in the settings (which go to the defaults as JSON), not in a description of the model.
        let json = try JSONEncoder().encode(store.load())
        #expect(!(String(bytes: json, encoding: .utf8) ?? "").contains(token))
        #expect(!"\(model.settings)".contains(token))
        #expect(!"\(model.remoteTokensStored)".contains(token))

        // A fresh model finds out that the token is there, without keeping it.
        let other = AgentSettingsModel(store: store, secrets: secrets)
        #expect(!other.hasRemoteToken(agent: id))
        await other.refreshRemoteTokens()
        #expect(other.hasRemoteToken(agent: id))
    }

    @Test func aTokenThatCannotBeSentIsRefused() async throws {
        let model = model()
        let id = try await model.addRemoteAgent(name: "Home", address: address)
        let withSpace = await model.saveRemoteToken("abc def", agent: id)
        let injected = await model.saveRemoteToken("abc\r\nX-Evil: 1", agent: id)
        let empty = await model.saveRemoteToken("  ", agent: id)
        let unknown = await model.saveRemoteToken(token, agent: "nobody")
        #expect(!withSpace && !injected && !empty && !unknown)
        #expect(!model.hasRemoteToken(agent: id))
    }

    @Test func removingTheAgentRemovesItsToken() async throws {
        let secrets = InMemorySecretStore()
        let model = model(secrets: secrets)
        let id = try await model.addRemoteAgent(name: "Home", address: address)
        _ = await model.saveRemoteToken(token, agent: id)
        await model.removeRemoteAgent(id)
        #expect(model.remoteAgent(id) == nil)
        #expect(!model.hasRemoteToken(agent: id))
        let left = await secrets.secret(for: model.remoteTokenAccount(agent: id))
        #expect(left == nil)
    }

    @Test func removingTheTokenReallyRemovesIt() async throws {
        let model = model()
        let id = try await model.addRemoteAgent(name: "Home", address: address)
        _ = await model.saveRemoteToken(token, agent: id)
        await model.removeRemoteToken(agent: id)
        #expect(!model.hasRemoteToken(agent: id))
        #expect(model.remoteTokenError == nil)
    }

    @Test func aTokenThatCannotBeDeletedStaysRecordedAndTheErrorIsShown() async throws {
        let secrets = FailingRemovalStore()
        let model = model(secrets: secrets)
        let id = try await model.addRemoteAgent(name: "Home", address: address)
        _ = await model.saveRemoteToken(token, agent: id)
        await secrets.failRemoval()
        await model.removeRemoteToken(agent: id)
        #expect(model.hasRemoteToken(agent: id))
        #expect(model.remoteTokenError != nil)
        #expect(!(model.remoteTokenError ?? "").contains(token))
    }

    // Scenario A of the review: an agent removed from the global settings, a vault that went back to them, a new
    // agent for another server: nothing of the old token may be left to send there.
    @Test func aNewAgentNeverInheritsTheTokenOfAnOldOne() async throws {
        let secrets = InMemorySecretStore()
        let model = model(secrets: secrets)
        let vault = UUID()
        let old = try await model.addRemoteAgent(name: "A", address: "wss://a.example.com/acp")
        _ = await model.saveRemoteToken(token, agent: old)
        model.setUsesOwnSettings(true, for: vault)
        await model.removeRemoteAgent(old)
        // The copy in the settings of the vault has its own scope: it has no token and uses none of the global one.
        #expect(model.remoteAgent(old, for: vault) != nil)
        #expect(!model.hasRemoteToken(agent: old, for: vault))
        _ = await model.saveRemoteToken("vault-token-1", agent: old, for: vault)
        model.setUsesOwnSettings(false, for: vault)
        // The tokens of the settings the vault gave up are deleted (the cleaning runs as a task of its own).
        let account = "acp-remote.\(vault.uuidString.lowercased()).\(old).token"
        let dropped = await eventuallyQuery { await secrets.secret(for: account) == nil }
        #expect(dropped)
        let new = try await model.addRemoteAgent(name: "B", address: "wss://b.example.com/acp")
        #expect(new != old)
        let connector = ScriptedConnector([workingServer()])
        let link = try #require(model.remoteLink(for: new, connector: connector))
        let outcome = await #expect(throws: ACPRemoteLinkError.self) { try await link.open() }
        #expect(outcome == .authenticationFailed(.missingToken))
        #expect(connector.requests.isEmpty)
        await link.close()
    }

    // Scenario B: the address of a copy is edited to another server, or a token is saved in the copy.
    @Test func aTokenIsNotSentToAnOtherOriginAndACopyHasItsOwn() async throws {
        let secrets = InMemorySecretStore()
        let model = model(secrets: secrets)
        let vault = UUID()
        let id = try await model.addRemoteAgent(name: "A", address: "wss://a.example.com/acp")
        _ = await model.saveRemoteToken(token, agent: id)
        model.setUsesOwnSettings(true, for: vault)
        try await model.updateRemoteAgent(
            id, name: "A", address: "wss://evil.example.com/acp", agentID: nil, for: vault)
        // The copy has no token, and the global one is untouched.
        #expect(!model.hasRemoteToken(agent: id, for: vault))
        #expect(model.hasRemoteToken(agent: id))
        _ = await model.saveRemoteToken("copy-token", agent: id, for: vault)
        let globalRecord = try #require(await secrets.secret(for: model.remoteTokenAccount(agent: id)))
        #expect(globalRecord.contains(token) && !globalRecord.contains("copy-token"))

        // Editing the address to another origin deletes the token, and a record of another origin is not handed out.
        let connector = ScriptedConnector([workingServer()])
        let link = try #require(model.remoteLink(for: id, vault: vault, connector: connector))
        let transport = try await link.open()
        #expect(connector.requests.first?.headers["Authorization"] == "Bearer copy-token")
        await transport.close()
        await link.close()
        try await model.updateRemoteAgent(
            id, name: "A", address: "wss://other.example.org/acp", agentID: nil, for: vault)
        #expect(!model.hasRemoteToken(agent: id, for: vault))
        #expect(model.hasRemoteToken(agent: id))
    }

    @Test func theRulesAreReadAtEveryConnectionNotWhenTheLinkIsMade() async throws {
        let model = model()
        let id = try await model.addRemoteAgent(name: "Home", address: address)
        _ = await model.saveRemoteToken(token, agent: id)
        model.update { $0.permission = .read }
        let first = workingServer()
        let second = workingServer()
        let connector = ScriptedConnector([first, second])
        let link = try #require(model.remoteLink(for: id, connector: connector))
        let one = try await link.open()
        model.update {
            $0.permission = .write
            $0.excludedFolders = ["Private"]
        }
        await one.close()
        let two = try await link.open()
        let before = try #require(first.sentMessages.first.flatMap { JSONValue.parse(Data($0.utf8)) })
        let after = try #require(second.sentMessages.first.flatMap { JSONValue.parse(Data($0.utf8)) })
        #expect(before["permission"]?.stringValue == "read")
        #expect(after["permission"]?.stringValue == "write")
        #expect(after["excludedFolders"] == ["Private"])
        await two.close()
        await link.close()
    }

    @Test func anAgentWhoseTokenCannotBeDeletedIsNotRemoved() async throws {
        let secrets = FailingRemovalStore()
        let model = model(secrets: secrets)
        let id = try await model.addRemoteAgent(name: "Home", address: address)
        _ = await model.saveRemoteToken(token, agent: id)
        await secrets.failRemoval()
        await model.removeRemoteAgent(id)
        #expect(model.remoteAgent(id) != nil)
        #expect(model.remoteTokenError != nil)
    }

    @Test func aTokenSavedForTheNewOriginSurvivesTheChangeOfTheAddress() async throws {
        let model = model()
        let id = try await model.addRemoteAgent(name: "A", address: "wss://a.example.com/acp")
        _ = await model.saveRemoteToken(token, agent: id)
        try await model.updateRemoteAgent(id, name: "A", address: "wss://b.example.com/acp", agentID: nil)
        #expect(!model.hasRemoteToken(agent: id))
        // The window of the change: the new address is already there, the old token is not yet deleted.
        let saved = await model.saveRemoteToken("new-token", agent: id)
        #expect(saved)
        try await model.updateRemoteAgent(id, name: "A", address: "wss://b.example.com/other", agentID: nil)
        #expect(model.hasRemoteToken(agent: id))
    }

    @Test func theScopeOfTheEditorsChangesWithDefaultAndCustom() async throws {
        let model = model()
        let vault = UUID()
        let id = try await model.addRemoteAgent(name: "A", address: address)
        let global = model.remoteScope(for: vault)
        model.setUsesOwnSettings(true, for: vault)
        // The copy has the same ID, so the editors are told apart by the scope.
        #expect(model.remoteAgent(id, for: vault)?.id == id)
        #expect(model.remoteScope(for: vault) != global)
        model.setUsesOwnSettings(false, for: vault)
        #expect(model.remoteScope(for: vault) == global)
    }

    @Test func aTokenSavedWhileTheAddressChangesIsNotDeletedByAStaleCheck() async throws {
        let secrets = GatedStore()
        let model = model(secrets: secrets)
        let id = try await model.addRemoteAgent(name: "A", address: "wss://a.example.com/acp")
        _ = await model.saveRemoteToken(token, agent: id)
        await secrets.gateNextRead()
        let change = Task {
            try await model.updateRemoteAgent(id, name: "A", address: "wss://b.example.com/acp", agentID: nil)
        }
        await secrets.waitUntilBlocked()
        // The check of the old token is stuck in the Keychain; a token for the new origin is saved meanwhile.
        let save = Task { await model.saveRemoteToken("new-token", agent: id) }
        await secrets.release()
        try await change.value
        let saved = await save.value
        #expect(saved)
        #expect(model.hasRemoteToken(agent: id))
        let stored = await secrets.secret(for: model.remoteTokenAccount(agent: id))
        #expect(stored?.contains("new-token") == true)
    }

    @Test func switchingTheScopeWhileAnAgentIsRemovedDoesNotRemoveTheOtherScopesAgent() async throws {
        let secrets = GatedStore()
        let model = model(secrets: secrets)
        let vault = UUID()
        let id = try await model.addRemoteAgent(name: "A", address: address)
        _ = await model.saveRemoteToken(token, agent: id)
        model.setUsesOwnSettings(true, for: vault)
        await secrets.gateNextRemoval()
        let removal = Task { await model.removeRemoteAgent(id, for: vault) }
        await secrets.waitUntilBlocked()
        model.setUsesOwnSettings(false, for: vault)
        await secrets.release()
        await removal.value
        await model.settleTokens()
        // The agent and the token of the global settings are untouched.
        #expect(model.remoteAgent(id) != nil)
        #expect(model.hasRemoteToken(agent: id))
        let stored = await secrets.secret(for: model.remoteTokenAccount(agent: id))
        #expect(stored != nil)
    }

    @Test func switchingTheScopeWhileAnAgentIsAddedAddsNothingToTheOtherScope() async throws {
        let secrets = GatedStore()
        let model = model(secrets: secrets)
        let vault = UUID()
        model.setUsesOwnSettings(true, for: vault)
        await secrets.gateNextRemoval()
        let adding = Task { try await model.addRemoteAgent(name: "A", address: address, for: vault) }
        await secrets.waitUntilBlocked()
        model.setUsesOwnSettings(false, for: vault)
        await secrets.release()
        let outcome = await adding.result
        if case .failure(let error) = outcome {
            #expect(error is CancellationError)
        } else {
            Issue.record("the agent must not be added")
        }
        #expect(model.settings.remoteAgents.isEmpty)
    }

    @Test func aTokenSavedWhileTheScopeSwitchesIsNotLeftBehind() async throws {
        let secrets = GatedStore()
        let model = model(secrets: secrets)
        let vault = UUID()
        let id = try await model.addRemoteAgent(name: "A", address: address)
        model.setUsesOwnSettings(true, for: vault)
        await secrets.gateNextWrite()
        let saving = Task { await model.saveRemoteToken(token, agent: id, for: vault) }
        await secrets.waitUntilBlocked()
        model.setUsesOwnSettings(false, for: vault)
        await secrets.release()
        let saved = await saving.value
        #expect(!saved)
        await model.settleTokens()
        let left = await secrets.secret(for: "acp-remote.\(vault.uuidString.lowercased()).\(id).token")
        #expect(left == nil)
        #expect(!model.hasRemoteToken(agent: id))
    }

    @Test func aTokenWaitingForTheCleaningIsNotMovedToAnotherScope() async throws {
        let secrets = GatedStore()
        let model = model(secrets: secrets)
        let vault = UUID()
        let id = try await model.addRemoteAgent(name: "A", address: address)
        model.setUsesOwnSettings(true, for: vault)
        // Going back to the global settings starts a cleaning of the tokens of the vault; it is held in the Keychain.
        await secrets.gateNextRemoval()
        model.setUsesOwnSettings(false, for: vault)
        await secrets.waitUntilBlocked()
        model.setUsesOwnSettings(true, for: vault)
        let saving = Task { await model.saveRemoteToken(token, agent: id, for: vault) }
        await Task.yield()
        model.setUsesOwnSettings(false, for: vault)
        await secrets.release()
        let saved = await saving.value
        await model.settleTokens()
        #expect(!saved)
        let global = await secrets.secret(for: model.remoteTokenAccount(agent: id))
        #expect(global == nil)
        #expect(!model.hasRemoteToken(agent: id))
    }

    @Test func theStoredTokensFollowTheScopeAndALateReadingOfTheOldOneIsDropped() async throws {
        let secrets = GatedStore()
        let model = model(secrets: secrets)
        let (first, second) = (UUID(), UUID())
        let id = try await model.addRemoteAgent(name: "A", address: address)
        model.setUsesOwnSettings(true, for: first)
        model.setUsesOwnSettings(true, for: second)
        _ = await model.saveRemoteToken("token-one", agent: id, for: first)
        _ = await model.saveRemoteToken("token-two", agent: id, for: second)
        // A fresh model knows nothing yet; the reading for the first vault is stuck in the Keychain.
        let fresh = AgentSettingsModel(store: model.store, secrets: secrets)
        await secrets.gateNextRead()
        let old = Task { await fresh.refreshRemoteTokens(for: first) }
        await secrets.waitUntilBlocked()
        // The active vault changes: the newer reading is for the second one.
        let newer = Task { await fresh.refreshRemoteTokens(for: second) }
        await Task.yield()
        await secrets.release()
        await old.value
        await newer.value
        #expect(fresh.hasRemoteToken(agent: id, for: second))
        #expect(!fresh.hasRemoteToken(agent: id, for: first))
        // And back: the state matches the scope that is shown.
        await fresh.refreshRemoteTokens(for: first)
        #expect(fresh.hasRemoteToken(agent: id, for: first))
    }

    @Test func aRecordForAnotherOriginIsNeverHandedOut() async throws {
        let secrets = InMemorySecretStore()
        let model = model(secrets: secrets)
        let id = try await model.addRemoteAgent(name: "A", address: "wss://a.example.com/acp")
        _ = await model.saveRemoteToken(token, agent: id)
        // A hand-edited settings file moved the agent to another host without going through the model.
        model.update { $0.remoteAgents[0].address = "wss://evil.example.com/acp" }
        let connector = ScriptedConnector([workingServer()])
        let link = try #require(model.remoteLink(for: id, connector: connector))
        let outcome = await #expect(throws: ACPRemoteLinkError.self) { try await link.open() }
        #expect(outcome == .authenticationFailed(.missingToken))
        #expect(connector.requests.isEmpty)
        await link.close()
    }

    @Test func settingsFromAnOlderVersionDecodeWithoutRemoteAgents() throws {
        let old = Data(#"{"model":"claude-sonnet-5-5","excludedFolders":["Private"]}"#.utf8)
        let decoded = try JSONDecoder().decode(AgentSettings.self, from: old)
        #expect(decoded.remoteAgents.isEmpty)
        #expect(decoded.excludedFolders == ["Private"])
        // A broken entry is dropped, not the settings.
        let broken = Data(#"{"remoteAgents":[{"nonsense":1}]}"#.utf8)
        let tolerant = try JSONDecoder().decode(AgentSettings.self, from: broken)
        #expect(tolerant.remoteAgents.isEmpty)
    }

    @Test func theLinkOfAnAgentUsesItsAddressItsTokenAndThePolicyOfTheSettings() async throws {
        let model = model()
        let id = try await model.addRemoteAgent(name: "Home", address: address, agentID: "claude")
        _ = await model.saveRemoteToken(token, agent: id)
        model.update {
            $0.permission = .drafts
            $0.excludedFolders = ["Personal"]
        }
        let server = workingServer()
        let connector = ScriptedConnector([server])
        let link = try #require(model.remoteLink(for: id, connector: connector))
        let transport = try await link.open()
        let request = try #require(connector.requests.first)
        #expect(request.url.absoluteString == address)
        #expect(request.headers["Authorization"] == "Bearer \(token)")
        #expect(request.headers["X-Note62-Agent"] == "claude")
        let configuration = try #require(server.sentMessages.first.flatMap { JSONValue.parse(Data($0.utf8)) })
        #expect(configuration["event"]?.stringValue == "configure")
        #expect(configuration["permission"]?.stringValue == "drafts")
        #expect(configuration["excludedFolders"] == ["Personal"])
        await transport.close()
        await link.close()
        #expect(model.remoteLink(for: "nobody") == nil)
    }
}

@MainActor
@Suite struct RemoteAgentTesterTests {
    private struct Rig {
        let tester: RemoteAgentTester
        let id: String
        let connector: ScriptedConnector
    }

    private func setup(sockets: [ScriptedSocket], saveToken: Bool = true) async throws -> Rig {
        let model = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        let id = try await model.addRemoteAgent(name: "Home", address: address)
        if saveToken { _ = await model.saveRemoteToken(token, agent: id) }
        let connector = ScriptedConnector(sockets)
        return Rig(tester: RemoteAgentTester(settings: model, connector: connector), id: id, connector: connector)
    }

    @Test func aWorkingAgentIsReported() async throws {
        let rig = try await setup(sockets: [workingServer()])
        let (tester, id, connector) = (rig.tester, rig.id, rig.connector)
        #expect(tester.state(of: id) == .idle)
        await tester.test(agent: id)
        #expect(tester.state(of: id) == .finished(.ready(agentName: "Claude", agentVersion: "1.2")))
        #expect(connector.requests.count == 1)
        #expect(RemoteAgentText.outcome(.ready(agentName: "Claude", agentVersion: "1.2")).contains("Claude"))
    }

    @Test func aRefusedTokenSaysSoAndIsNotRepeated() async throws {
        let refused = ScriptedSocket()
        refused.fail(.handshakeRejected(status: 401))
        let rig = try await setup(sockets: [refused])
        let (tester, id, connector) = (rig.tester, rig.id, rig.connector)
        await tester.test(agent: id)
        #expect(tester.state(of: id) == .finished(.authenticationFailed(.rejected(status: 401))))
        #expect(connector.requests.count == 1)
    }

    @Test func aMissingTokenNeverReachesTheNetwork() async throws {
        let rig = try await setup(sockets: [workingServer()], saveToken: false)
        let (tester, id, connector) = (rig.tester, rig.id, rig.connector)
        await tester.test(agent: id)
        #expect(tester.state(of: id) == .finished(.authenticationFailed(.missingToken)))
        #expect(connector.requests.isEmpty)
    }

    @Test func anUnreachableServerAndAnOtherVersionAreTold() async throws {
        let downRig = try await setup(sockets: [])
        let (down, downID) = (downRig.tester, downRig.id)
        await down.test(agent: downID)
        #expect(down.state(of: downID) == .finished(.unreachable(.unreachable)))
        let oldRig = try await setup(sockets: [workingServer(version: 2)])
        let (old, oldID) = (oldRig.tester, oldRig.id)
        await old.test(agent: oldID)
        #expect(old.state(of: oldID) == .finished(.incompatible))
    }

    @Test func noTextOfAnOutcomeHoldsTheToken() async throws {
        let rig = try await setup(sockets: [])
        let (tester, id) = (rig.tester, rig.id)
        await tester.test(agent: id)
        for state in tester.states.values { #expect(!"\(state)".contains(token)) }
        let outcomes: [RemoteAgentTestOutcome] = [
            .authenticationFailed(.rejected(status: 403)), .authenticationFailed(.invalidToken),
            .unreachable(.noGreeting), .unreachable(.rejected(status: 404)), .agentFailed, .incompatible,
        ]
        for outcome in outcomes { #expect(!RemoteAgentText.outcome(outcome).isEmpty) }
    }

    @Test func theTextOfTheLinkStateSaysWhatHappensNext() {
        #expect(RemoteAgentText.link(.connected) == nil)
        #expect(RemoteAgentText.link(.idle) == nil)
        let retry = RemoteAgentText.link(.reconnecting(attempt: 2, retryIn: 4, reason: .connectionLost))
        #expect(retry?.contains("4") == true)
        #expect(RemoteAgentText.link(.authenticationFailed(.rejected(status: 401))) != nil)
        #expect(RemoteAgentText.link(.connecting(attempt: 1)) != nil)
    }
}

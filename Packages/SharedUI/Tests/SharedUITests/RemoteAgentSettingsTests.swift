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

    func send(_ text: String) async throws { lock.withLock { onSend }?(text) }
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
    socket.push("{\"event\":\"hello\",\"protocol\":1}")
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
        secrets: InMemorySecretStore = InMemorySecretStore()
    ) -> AgentSettingsModel {
        AgentSettingsModel(store: store, secrets: secrets)
    }

    @Test func addsAnAgentWithANormalizedAddressAndAName() throws {
        let model = model()
        let id = try model.addRemoteAgent(name: "  ", address: " https://agents.example.com/acp ", agentID: "claude")
        let agent = try #require(model.remoteAgent(id))
        #expect(agent.address == "wss://agents.example.com/acp")
        #expect(agent.name == "agents.example.com")
        #expect(agent.agentID == "claude")
        #expect(agent.endpoint?.url.absoluteString == "wss://agents.example.com/acp")
        let second = try model.addRemoteAgent(name: "Home", address: address)
        #expect(second == "remote-2")
        #expect(model.settings.remoteAgents.map(\.name) == ["agents.example.com", "Home"])
    }

    @Test func anInvalidAddressAddsNothingAndSaysWhy() throws {
        let model = model()
        #expect(throws: ACPRemoteAddressError.insecure) {
            try model.addRemoteAgent(name: "x", address: "ws://example.com")
        }
        #expect(throws: ACPRemoteAddressError.hasQuery) {
            try model.addRemoteAgent(name: "x", address: "wss://example.com/acp?token=abc")
        }
        #expect(throws: ACPRemoteAddressError.empty) { try model.addRemoteAgent(name: "x", address: "") }
        #expect(model.settings.remoteAgents.isEmpty)
        let valid = AgentSettingsModel.validateRemoteAddress("ws://localhost:9000/acp")
        let refused = AgentSettingsModel.validateRemoteAddress("ws://example.com")
        #expect(valid == .success(try ACPRemoteEndpoint(address: "ws://localhost:9000/acp")))
        #expect(refused == .failure(.insecure))
        // Every refusal has a text for the person.
        for error: ACPRemoteAddressError in [
            .empty, .malformed, .insecure, .hasCredentials, .hasQuery, .hasFragment, .missingHost, .invalidAgentID,
        ] {
            #expect(!RemoteAgentText.address(error).isEmpty)
        }
    }

    @Test func updatingKeepsTheOldValuesWhenTheNewOnesAreInvalid() throws {
        let model = model()
        let id = try model.addRemoteAgent(name: "Home", address: address)
        #expect(throws: ACPRemoteAddressError.insecure) {
            try model.updateRemoteAgent(id, name: "Home 2", address: "ws://example.com", agentID: nil)
        }
        #expect(model.remoteAgent(id)?.name == "Home")
        try model.updateRemoteAgent(id, name: "Work", address: "wss://other.example.com/acp", agentID: "codex")
        #expect(
            model.remoteAgent(id)
                == RemoteACPAgentSetting(id: id, name: "Work", address: "wss://other.example.com/acp", agentID: "codex")
        )
    }

    @Test func theTokenLivesOnlyInTheSecretStore() async throws {
        let secrets = InMemorySecretStore()
        let store = MemoryAgentSettingsStore()
        let model = model(store, secrets: secrets)
        let id = try model.addRemoteAgent(name: "Home", address: address)
        let saved = await model.saveRemoteToken("  \(token)\n", agent: id)
        #expect(saved)
        #expect(model.hasRemoteToken(agent: id))
        let stored = await secrets.secret(for: model.remoteTokenAccount(agent: id))
        #expect(stored == token)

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
        let id = try model.addRemoteAgent(name: "Home", address: address)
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
        let id = try model.addRemoteAgent(name: "Home", address: address)
        _ = await model.saveRemoteToken(token, agent: id)
        await model.removeRemoteAgent(id)
        #expect(model.remoteAgent(id) == nil)
        #expect(!model.hasRemoteToken(agent: id))
        let left = await secrets.secret(for: model.remoteTokenAccount(agent: id))
        #expect(left == nil)
    }

    @Test func aCopyInTheSettingsOfAVaultKeepsTheSharedToken() async throws {
        let model = model()
        let vault = UUID()
        let id = try model.addRemoteAgent(name: "Home", address: address)
        model.setUsesOwnSettings(true, for: vault)
        _ = await model.saveRemoteToken(token, agent: id)
        await model.removeRemoteAgent(id, for: vault)
        #expect(model.remoteAgent(id) != nil)
        #expect(model.hasRemoteToken(agent: id))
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

    @Test func theLinkOfAnAgentUsesItsAddressAndItsTokenInTheHeader() async throws {
        let model = model()
        let id = try model.addRemoteAgent(name: "Home", address: address, agentID: "claude")
        _ = await model.saveRemoteToken(token, agent: id)
        let connector = ScriptedConnector([workingServer()])
        let link = try #require(model.remoteLink(for: id, connector: connector))
        let transport = try await link.open()
        let request = try #require(connector.requests.first)
        #expect(request.url.absoluteString == address)
        #expect(request.headers["Authorization"] == "Bearer \(token)")
        #expect(request.headers["X-Note62-Agent"] == "claude")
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
        let id = try model.addRemoteAgent(name: "Home", address: address)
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

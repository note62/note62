import Foundation
import Testing

@testable import AgentKit

#if canImport(Network) && canImport(Darwin)
import Network

private final class Latch: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func claim() -> Bool {
        lock.withLock {
            defer { taken = true }; return !taken
        }
    }
}

/// A WebSocket server on the loopback of the test process (Network framework, no dependency). It stands for the
/// server side of the protocol: it checks the headers of the upgrade, says hello, echoes, and closes with codes.
private final class RemoteLoopbackServer: @unchecked Sendable {
    enum Behavior: Sendable {
        /// Says hello, then answers every text message with the same text.
        case echo
        /// Closes at once with this application close code.
        case closeAtOnce(UInt16)
        /// Refuses the upgrade.
        case rejectUpgrade
        /// Says hello, then sends a message of this many bytes.
        case sendLarge(Int)
    }

    private var listener: NWListener!
    private let queue = DispatchQueue(label: "note62.tests.loopback-ws")
    private let lock = NSLock()
    private var headerLists: [[String: String]] = []
    private var kept: [NWConnection] = []
    private(set) var port: UInt16 = 0

    var upgradeHeaders: [[String: String]] { lock.withLock { headerLists } }

    init(_ behavior: Behavior) async throws {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        options.setClientRequestHandler(queue) { [weak self] _, additionalHeaders in
            var headers: [String: String] = [:]
            for (name, value) in additionalHeaders { headers[name.lowercased()] = value }
            self?.lock.withLock { self?.headerLists.append(headers) }
            if case .rejectUpgrade = behavior { return NWProtocolWebSocket.Response(status: .reject, subprotocol: nil) }
            return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
        }
        let parameters = NWParameters(tls: nil)
        parameters.requiredInterfaceType = .loopback
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        let listener = try NWListener(using: parameters, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            self.lock.withLock { self.kept.append(connection) }
            connection.start(queue: self.queue)
            self.serve(connection, behavior)
        }
        self.listener = listener
        port = try await withCheckedThrowingContinuation { continuation in
            let once = Latch()
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.claim() { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        for connection in lock.withLock({ kept }) { connection.cancel() }
    }

    private func send(_ text: String, on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "text", metadata: [metadata])
        connection.send(content: Data(text.utf8), contentContext: context, completion: .contentProcessed { _ in })
    }

    private func serve(_ connection: NWConnection, _ behavior: Behavior) {
        switch behavior {
        case .rejectUpgrade:
            return
        case .closeAtOnce(let code):
            let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
            metadata.closeCode = .privateCode(code)
            let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
            connection.send(content: nil, contentContext: context, isComplete: true, completion: .idempotent)
        case .sendLarge(let count):
            send("{\"event\":\"hello\",\"protocol\":1}", on: connection)
            send(String(repeating: "x", count: count), on: connection)
        case .echo:
            send("{\"event\":\"hello\",\"protocol\":1}", on: connection)
            receiveLoop(connection)
        }
    }

    private func receiveLoop(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] data, context, _, error in
            guard let self, error == nil else { return }
            let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
            if let data, !data.isEmpty, (metadata as? NWProtocolWebSocket.Metadata)?.opcode == .text {
                self.send((String(bytes: data, encoding: .utf8) ?? ""), on: connection)
            }
            self.receiveLoop(connection)
        }
    }
}

/// The real socket of the application against a real WebSocket server on the loopback: the headers, the framing,
/// the close codes and the limit of a message.
@Suite("ACP remote: URLSession socket over the loopback")
struct ACPRemoteLoopbackTests {
    private func link(
        port: UInt16, options: ACPRemoteOptions = ACPRemoteOptions(), sleeper: ManualSleeper = ManualSleeper()
    ) throws -> ACPRemoteLink {
        ACPRemoteLink(
            endpoint: try ACPRemoteEndpoint(address: "ws://127.0.0.1:\(port)/v/main/.note62d/acp", agentID: "claude"),
            token: { remoteToken }, connector: URLSessionACPRemoteSocketConnector(pongTimeout: 5), options: options,
            sleep: sleeper.sleeper(), random: { 0 })
    }

    @Test func sendsTheTokenInTheHeaderAndExchangesMessages() async throws {
        let server = try await RemoteLoopbackServer(.echo)
        defer { server.stop() }
        let link = try link(port: server.port)
        let transport = try await link.open()
        try await transport.send(Data("{\"jsonrpc\":\"2.0\",\"method\":\"ping\"}".utf8))
        var iterator = transport.messages.makeAsyncIterator()
        let echoed = try await iterator.next()
        #expect(echoed.map(utf8) == "{\"jsonrpc\":\"2.0\",\"method\":\"ping\"}")

        let headers = try #require(server.upgradeHeaders.first)
        #expect(headers["authorization"] == "Bearer \(remoteToken)")
        #expect(headers["x-note62-acp"] == "1")
        #expect(headers["x-note62-agent"] == "claude")
        await link.close()
    }

    @Test func aCloseCodeOfTheServerMeansTheTokenWasRefused() async throws {
        let server = try await RemoteLoopbackServer(.closeAtOnce(4_401))
        defer { server.stop() }
        let link = try link(port: server.port)
        let failure = await #expect(throws: ACPRemoteLinkError.self) { try await link.open() }
        #expect(failure == .authenticationFailed(.rejected(status: 401)))
        await link.close()
    }

    @Test func anUpgradeThatIsRefusedIsAnOutageThatIsRetried() async throws {
        let server = try await RemoteLoopbackServer(.rejectUpgrade)
        defer { server.stop() }
        let sleeper = ManualSleeper()
        let link = try link(port: server.port, sleeper: sleeper)
        let states = StateReader(link.states)
        let waiting = Task { try await link.open() }
        // The server may answer the refusal or not; either way the hello does not come, and the pause ends it.
        await sleeper.release(ACPRemoteOptions().helloTimeout)
        let down = await states.wait {
            if case .reconnecting = $0 { true } else { false }
        }
        guard case .reconnecting(1, _, let reason)? = down else {
            Issue.record("expected an outage, got \(String(describing: down))")
            return
        }
        #expect(reason == .noGreeting || reason == .unreachable || reason == .rejected(status: 403))
        waiting.cancel()
        await link.close()
    }

    @Test func aMessageOverTheLimitEndsTheConnection() async throws {
        let server = try await RemoteLoopbackServer(.sendLarge(5_000))
        defer { server.stop() }
        var options = ACPRemoteOptions()
        options.maxMessageBytes = 1_024
        let link = try link(port: server.port, options: options)
        let states = StateReader(link.states)
        let transport = try await link.open()
        let down = await states.wait {
            if case .reconnecting = $0 { true } else { false }
        }
        guard case .reconnecting(_, _, let reason)? = down else {
            Issue.record("expected an outage, got \(String(describing: down))")
            return
        }
        #expect(reason == .protocolViolation || reason == .connectionLost || reason == .closed(code: 1_009))
        let ended = await Result { for try await _ in transport.messages {} }
        #expect(throws: ACPError.self) { try ended.get() }
        await link.close()
    }
}
#endif

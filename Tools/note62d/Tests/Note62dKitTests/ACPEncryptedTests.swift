import AgentKit
import Foundation
import HTTPTypes
import Logging
import NIOCore
import SyncKit
import Testing
import WSClient

@testable import Note62dKit

/// The connection of a remote agent of a vault with encrypted transfer (ADR 0014), over a real socket.
private struct EncryptedAgentEnv {
    let env: Env
    let key: VaultKey
    let vaultID: String
    let log = LineBox()

    var security: AgentChannelSecurity { .encrypted(key: key, vaultID: vaultID) }

    init(tamper: (TransportFiles) throws -> Void = { _ in }) async throws {
        let scripts = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
            "note62d-agent-\(UUID().uuidString)", isDirectory: true)
        let script = try FakeAgent.install(into: scripts)
        var original: VaultKey?
        let log = log
        let encrypted = try await EncryptedEnv(
            adjust: { configuration in
                configuration.tokens.append(
                    AccessToken(name: "agent-writer", secret: acpWriteSecret, permission: .write, scopes: [.acp]))
                configuration.acp.agents = [
                    ACPAgentConfiguration(name: "fake", command: "/bin/sh", arguments: [script])
                ]
                let base = URL(fileURLWithPath: configuration.vaultPath).deletingLastPathComponent()
                configuration.acp.workDirectory = base.appendingPathComponent("work", isDirectory: true).path
                configuration.acp.terminateGrace = 1
            }, log: { log.add($0) },
            tamper: { files in
                original = try TransportKeyFile.read(from: files.keyFile)
                try tamper(files)
            })
        env = encrypted.env
        key = try #require(original)
        vaultID = try VaultHeader.parse(Data(contentsOf: encrypted.files.header)).vaultID
    }

    var agentStarted: Bool { log.lines.contains { $0.contains("agent session started") } }
}

/// What the test sees of a connection: the frames as they were sent.
private final class RawLink {
    let outbound: WebSocketOutboundWriter
    private var iterator: WebSocketInboundMessageStream.AsyncIterator
    private(set) var frames: [Data] = []
    var channel: AgentChannel?
    private var nextID = 1

    init(_ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter) {
        self.outbound = outbound
        iterator = inbound.messages(maxSize: 32 * 1_048_576).makeAsyncIterator()
    }

    func sendText(_ text: String) async throws { try await outbound.write(.text(text)) }
    func sendFrame(_ frame: Data) async throws { try await outbound.write(.binary(ByteBuffer(bytes: frame))) }

    func seal(_ text: String) throws -> Data { try #require(channel).sender.seal(Data(text.utf8)) }
    func send(_ text: String) async throws { try await sendFrame(try seal(text)) }

    /// The next message as text, a sealed one opened; nil when the server closed the connection.
    func next() async throws -> String? {
        switch try await iterator.next() {
        case .text(let text)?: return text
        case .binary(let buffer)?:
            let frame = Data(buffer.readableBytesView)
            frames.append(frame)
            return String(bytes: try #require(channel).receiver.open(frame), encoding: .utf8)
        case nil: return nil
        }
    }

    /// The client's greeting in answer to the offer of the server; the hello is the first sealed message.
    func handshake(_ security: AgentChannelSecurity) async throws {
        let offered = try #require(try await next())
        let offer = try JSONDecoder().decode(AgentChannelGreeting.self, from: Data(offered.utf8))
        let answer = try AgentChannelHandshake.answer(offer, security)
        channel = answer.channel
        let greeting = try JSONEncoder().encode(answer.answer)
        try await sendText(try #require(String(bytes: greeting, encoding: .utf8)))
    }

    func request(_ method: String, _ params: String = "{}") async throws -> [String] {
        let id = nextID
        nextID += 1
        try await send(#"{"jsonrpc":"2.0","id":\#(id),"method":"\#(method)","params":\#(params)}"#)
        var received: [String] = []
        while let message = try await next() {
            received.append(message)
            if message.contains(#""id":\#(id),"#) { break }
        }
        return received
    }

    func drain() async throws {
        while try await next() != nil {}
    }
}

/// Connects (with the header of a client that can seal, unless `sealing` is false) and returns the close code and
/// reason of the server.
private func connect(
    port: Int, sealing: Bool = true, _ body: @escaping @Sendable (RawLink) async throws -> Void
) async throws -> (code: UInt16?, reason: String) {
    var headers = HTTPFields()
    headers[.authorization] = "Bearer \(acpWriteSecret)"
    headers[NoteServer.acpVersionHeader] = "1"
    if sealing { headers[NoteServer.acpEncryptionHeader] = "1" }
    let frame = try await WebSocketClient.connect(
        url: "ws://localhost:\(port)/.note62d/acp",
        configuration: .init(maxFrameSize: 1 << 24 + 4096, additionalHeaders: headers),
        logger: Logger(label: "test")
    ) { inbound, outbound, _ in
        try await body(RawLink(inbound, outbound))
    }
    return (frame.map { UInt16(webSocketErrorCode: $0.closeCode) }, frame?.reason ?? "")
}

/// `connect` for a connection that the server closes by itself soon after the upgrade.
private func connectRefused(
    port: Int, sealing: Bool = true, _ body: @escaping @Sendable (RawLink) async throws -> Void
) async throws -> (code: UInt16?, reason: String) {
    try await untilClosed { try await connect(port: port, sealing: sealing, body) }
}

private let configure = #"{"event":"configure"}"#

@Suite struct ACPEncryptedTests {
    @Test(.timeLimit(.minutes(1))) func theWholeConversationIsSealed() async throws {
        let setup = try await EncryptedAgentEnv()
        try await setup.env.live { port in
            _ = try await connect(port: port) { link in
                try await link.handshake(setup.security)
                let hello = try await link.next()
                #expect(hello == ACPSession.helloWithTools)
                try await link.send(configure)
                _ = try await link.request("initialize", #"{"protocolVersion":1}"#)
                _ = try await link.request("session/new", #"{"cwd":"/","mcpServers":[]}"#)
                let answer = try await link.request(
                    "session/prompt", #"{"sessionId":"s1","prompt":[{"type":"text","text":"cat Ostatní.md"}]}"#)
                #expect(answer.joined().contains("Žlutoučký"))
                // Everything after the greetings went sealed.
                #expect(link.frames.count >= 4)
                for frame in link.frames {
                    #expect(frame.range(of: Data("jsonrpc".utf8)) == nil)
                    #expect(frame.range(of: Data("Žlutoučký".utf8)) == nil)
                }
            }
        }
        try await setup.env.sessionsEnded()
    }

    /// What a client does wrong after the offer: each closes the connection with no reason and starts nothing.
    enum Fault: CaseIterable {
        case plainConfigure, plainGreetingAndConfigure, otherKey, changed, replayedHello, badGreeting
    }

    @Test(.timeLimit(.minutes(1)), arguments: Fault.allCases)
    func aClientThatDoesNotSealRightIsClosedAndNothingStarts(fault: Fault) async throws {
        let setup = try await EncryptedAgentEnv()
        try await setup.env.live { port in
            let closed = try await connect(port: port) { link in
                switch fault {
                case .plainGreetingAndConfigure:
                    _ = try await link.next()
                    try await link.sendText(configure)
                case .badGreeting:
                    _ = try await link.next()
                    try await link.sendText(#"{"version":2,"salt":""}"#)
                case .otherKey:
                    let other = try VaultKey.generate()
                    try await link.handshake(.encrypted(key: other, vaultID: setup.vaultID))
                    try await link.send(configure)
                    // The hello of the server does not open with this key.
                    _ = try? await link.next()
                case .plainConfigure:
                    try await link.handshake(setup.security)
                    _ = try await link.next()
                    try await link.sendText(configure)
                case .changed:
                    try await link.handshake(setup.security)
                    _ = try await link.next()
                    var frame = try link.seal(configure)
                    frame[frame.count - 1] ^= 1
                    try await link.sendFrame(frame)
                case .replayedHello:
                    try await link.handshake(setup.security)
                    _ = try await link.next()
                    try await link.sendFrame(try #require(link.frames.first))
                }
                _ = try? await link.drain()
            }
            #expect(closed.code == 1008)
            #expect(closed.reason.isEmpty)
        }
        try await setup.env.sessionsEnded()
        #expect(!setup.agentStarted)
    }

    @Test(.timeLimit(.minutes(1))) func aReplayedMessageEndsARunningSession() async throws {
        let setup = try await EncryptedAgentEnv()
        try await setup.env.live { port in
            let closed = try await connect(port: port) { link in
                try await link.handshake(setup.security)
                _ = try await link.next()
                let first = try link.seal(configure)
                try await link.sendFrame(first)
                _ = try await link.request("initialize", #"{"protocolVersion":1}"#)
                try await link.sendFrame(first)
                try await link.drain()
            }
            #expect(closed.code == 1008)
            #expect(closed.reason.isEmpty)
        }
        try await setup.env.sessionsEnded()
    }

    /// The app of before this: it gets a hello of another version and nothing is started.
    @Test(.timeLimit(.minutes(1))) func aClientWithoutEncryptionIsToldToUpdate() async throws {
        let setup = try await EncryptedAgentEnv()
        try await setup.env.live { port in
            let hellos = LineBox()
            let closed = try await connectRefused(port: port, sealing: false) { link in
                if let hello = try await link.next() { hellos.add(hello) }
                try? await link.sendText(configure)
                try await link.drain()
            }
            #expect(hellos.lines.last == ACPWire.incompatibleHello)
            #expect(closed.code == 1008)
        }
        try await setup.env.sessionsEnded()
        #expect(!setup.agentStarted)
    }

    @Test(.timeLimit(.minutes(1))) func aClientThatExpectsEncryptionOfAPlainVaultIsRefused() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            let hellos = LineBox()
            let closed = try await connectRefused(port: port) { link in
                if let hello = try await link.next() { hellos.add(hello) }
                try await link.drain()
            }
            #expect(hellos.lines.last == ACPWire.incompatibleHello)
            #expect(closed.code == 1008)
        }
        try await env.sessionsEnded()
    }

    @Test(.timeLimit(.minutes(1))) func aLockedVaultOffersNeitherPlainNorSealed() async throws {
        let setup = try await EncryptedAgentEnv(tamper: { files in
            try FileManager.default.removeItem(at: files.keyFile)
        })
        try await setup.env.live { port in
            for sealing in [true, false] {
                let closed = try await connectRefused(port: port, sealing: sealing) { link in
                    let message = try await link.next()
                    #expect(message == nil)
                }
                #expect(closed.code == 1013)
            }
        }
        #expect(!setup.agentStarted)
    }

    #if canImport(Darwin)
    /// The client of the app without the new part shows the refusal as another version and does not try again.
    @Test(.timeLimit(.minutes(1))) func theClientOfTheAppReportsAnotherVersion() async throws {
        let setup = try await EncryptedAgentEnv()
        try await setup.env.live { port in
            let link = ACPRemoteLink(
                endpoint: try ACPRemoteEndpoint(address: "ws://localhost:\(port)/.note62d/acp"),
                token: { acpWriteSecret }, connector: URLSessionACPRemoteSocketConnector())
            var failure: (any Error)?
            do {
                _ = try await link.open()
            } catch {
                failure = error
            }
            #expect(failure as? ACPRemoteLinkError == .failed(.unsupportedProtocol))
            await link.close()
        }
        #expect(!setup.agentStarted)
    }
    #endif
}

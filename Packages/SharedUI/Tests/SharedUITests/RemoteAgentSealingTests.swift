import AgentKit
import Foundation
import SyncKit
import Testing

@testable import SharedUI

/// A server of one connection, without a network: what it says is queued, what the client sends is kept.
private final class FakeSocket: ACPRemoteSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [ACPRemoteFrame]
    private(set) var texts: [String] = []
    private(set) var frames: [Data] = []
    private(set) var closedWith: Int?
    /// Makes what the client's greeting leads to.
    var onText: (@Sendable (String) -> [ACPRemoteFrame])?

    init(_ queued: [ACPRemoteFrame]) { self.queued = queued }

    func receive() async throws -> ACPRemoteFrame {
        let next = lock.withLock { queued.isEmpty ? nil : queued.removeFirst() }
        guard let next else { throw ACPRemoteSocketError.failed }
        return next
    }

    func send(_ text: String) async throws {
        let answers = onText?(text) ?? []
        lock.withLock {
            texts.append(text)
            queued += answers
        }
    }

    func send(_ data: Data) async throws {
        // A later message must not overtake an earlier one.
        try await Task.sleep(for: .milliseconds(data.count > 100 ? 20 : 0))
        lock.withLock { frames.append(data) }
    }

    func ping() async throws {}
    func close(code: Int) { lock.withLock { closedWith = closedWith ?? code } }
}

private final class FakeConnector: ACPRemoteSocketConnector, @unchecked Sendable {
    let socket: FakeSocket
    private(set) var request: ACPRemoteRequest?

    init(_ socket: FakeSocket) { self.socket = socket }

    func connect(_ request: ACPRemoteRequest, maxMessageBytes: Int) async throws -> any ACPRemoteSocket {
        self.request = request
        return socket
    }
}

private func key(_ first: UInt8 = 0) throws -> VaultKey {
    try VaultKey(rawBytes: Data((0..<32).map { first &+ UInt8($0) }))
}

private let request = ACPRemoteRequest(url: URL(filePath: "/"))

private func connect(_ socket: FakeSocket, _ security: AgentChannelSecurity) async throws -> any ACPRemoteSocket {
    try await SealedRemoteSocketConnector(base: FakeConnector(socket)) { security }
        .connect(request, maxMessageBytes: 1_000)
}

private func failure(_ work: () async throws -> Void) async -> ACPRemoteFailure? {
    do {
        try await work()
        return nil
    } catch ACPRemoteLinkError.failed(let failure) {
        return failure
    } catch {
        return nil
    }
}

private func text(_ value: some Encodable) throws -> String {
    try #require(String(bytes: try JSONEncoder().encode(value), encoding: .utf8))
}

/// The server's end of the channel after the client's greeting.
private final class Server: @unchecked Sendable {
    private let offer: AgentChannelOffer
    var channel: AgentChannel?
    let socket: FakeSocket

    init(key: VaultKey) throws {
        offer = try #require(
            try AgentChannelHandshake.offer(.encrypted(key: key, vaultID: "vault-test")))
        socket = FakeSocket([.text(try text(offer.greeting))])
        socket.onText = { [weak self] answer in
            guard let self, self.channel == nil,
                let greeting = try? JSONDecoder().decode(AgentChannelGreeting.self, from: Data(answer.utf8)),
                let channel = try? self.offer.accept(greeting),
                let hello = try? channel.sender.seal(Data("hello".utf8))
            else { return [] }
            self.channel = channel
            return [.binary(hello)]
        }
    }
}

struct RemoteAgentSealingTests {
    @Test func theMessagesAreSealedBothWaysInOrder() async throws {
        let server = try Server(key: try key())
        let connector = FakeConnector(server.socket)
        let socket = try await SealedRemoteSocketConnector(base: connector) {
            .encrypted(key: try? key(), vaultID: nil)
        }.connect(request, maxMessageBytes: 1_000)
        #expect(connector.request?.headers["X-Note62-ACP-Encryption"] == "1")
        #expect(try await socket.receive() == .text("hello"))

        // The first is slow to leave; the second still comes after it.
        let long = String(repeating: "a", count: 200)
        let first = Task { try await socket.send(long) }
        try await Task.sleep(for: .milliseconds(5))
        try await socket.send("b")
        try await first.value
        let channel = try #require(server.channel)
        let received = try server.socket.frames.map { try channel.receiver.open($0) }
        #expect(received == [Data(long.utf8), Data("b".utf8)])
    }

    @Test(arguments: [
        (#"{"event":"hello","protocol":1}"#, ACPRemoteFailure.unsupportedProtocol),
        (#"{"event":"hello","protocol":2,"encryption":"required"}"#, .unsupportedProtocol),
        (#"{"version":2,"salt":"","vaultID":"x"}"#, .protocolViolation),
        ("nonsense", .protocolViolation),
    ])
    func aServerThatDoesNotOfferEncryptionIsNotTalkedTo(first: String, expected: ACPRemoteFailure) async throws {
        let server = FakeSocket([.text(first)])
        let socket = try await connect(server, .encrypted(key: try key(), vaultID: nil))
        #expect(await failure { _ = try await socket.receive() } == expected)
        #expect(server.closedWith == 1008)
        #expect(server.texts.isEmpty)
        await #expect(throws: (any Error).self) { try await socket.send("configure") }
    }

    @Test func aMessageInTheClearOrOfAnotherKeyClosesTheConnection() async throws {
        for plain in [true, false] {
            let server = try Server(key: try key(plain ? 0 : 1))
            let socket = try await connect(server.socket, .encrypted(key: try key(), vaultID: nil))
            if plain {
                server.socket.onText = { _ in [.text(#"{"event":"hello","protocol":1}"#)] }
            }
            #expect(await failure { _ = try await socket.receive() } == .protocolViolation)
            #expect(server.socket.closedWith == 1008)
        }
    }

    @Test func withoutTheKeyThereIsNoConnection() async throws {
        let connector = FakeConnector(FakeSocket([]))
        let sealed = SealedRemoteSocketConnector(base: connector) { .encrypted(key: nil, vaultID: nil) }
        #expect(
            await failure { _ = try await sealed.connect(request, maxMessageBytes: 1) } == .encryptionKeyMissing)
        #expect(connector.request == nil)
        #expect(ACPRemoteFailure.encryptionKeyMissing.isPermanent)
    }

    @Test func aPlainConnectionIsLeftAlone() async throws {
        let server = FakeSocket([.text("x")])
        let connector = FakeConnector(server)
        let socket = try await SealedRemoteSocketConnector(base: connector) { .plain }
            .connect(request, maxMessageBytes: 1)
        #expect(connector.request?.headers.isEmpty == true)
        #expect(try await socket.receive() == .text("x"))
        try await socket.send("y")
        #expect(server.texts == ["y"])
    }

    /// Only an agent on the server of the encrypted synchronization, with the key of this device.
    @Test func theAccountOfTheVaultDecides() async throws {
        let vault = UUID()
        let stores = InMemorySyncStores()
        try stores.save(
            SyncAccount(webDAVURL: "https://notes.example.test/dav/", isEncrypted: true), vault: vault)
        let keys = InMemoryVaultKeyStore()
        let provider = RemoteAgentSecurity.provider(accounts: stores, keys: keys)
        let same = try ACPRemoteEndpoint(address: "wss://notes.example.test/.note62d/acp")
        let other = try ACPRemoteEndpoint(address: "wss://agents.example.test/.note62d/acp")
        func state(_ security: AgentChannelSecurity) -> String {
            switch security {
            case .plain: "plain"
            case .encrypted(let key, _): key == nil ? "locked" : "encrypted"
            }
        }
        #expect(state(await provider(vault, same)) == "locked")
        try await keys.saveKey(try key(), account: AdapterPreparation.keyAccount(vault))
        #expect(state(await provider(vault, same)) == "encrypted")
        #expect(state(await provider(vault, other)) == "plain")
        #expect(state(await provider(UUID(), same)) == "plain")
        #expect(state(await provider(nil, same)) == "plain")
    }
}

import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import MCPKit
import SyncKit
import Testing
import VaultKit

@testable import Note62dKit

private let agentSecret = "agent-secret-0123456789abcdefg"

private func endpoint(
    _ port: Int, token: String? = writeSecret, path: String = "/dav/.note62d/notify", peer: String? = nil
) -> NotificationEndpoint {
    var headers: [String: String] = [:]
    if let peer { headers[peerHeader.canonicalName] = peer }
    if let token { headers["Authorization"] = "Bearer \(token)" }
    return NotificationEndpoint(url: URL(string: "ws://localhost:\(port)\(path)")!, headers: headers)
}

private func live(
    _ env: Env, _ body: @escaping @Sendable (any TestClientProtocol, Int) async throws -> Void
) async throws {
    try await env.server.makeApplication().test(.live) { client in
        try await body(client, try #require(client.port))
    }
}

private func object(_ text: String) throws -> [String: String] {
    let value = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String])
    return value
}

@discardableResult
private func put(
    _ client: any TestClientProtocol, _ path: String, _ text: String, token: String = writeSecret
) async throws -> HTTPResponse.Status {
    let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
    return try await client.execute(
        uri: "/dav/" + encoded, method: .put, headers: bearer(token), body: ByteBuffer(string: text)
    ) { $0.status }
}

/// Opens a connection; it works only when the first message comes.
private func open(_ connector: TestChangeConnector, _ endpoint: NotificationEndpoint) async throws -> any ChangeSocket {
    let socket = try await connector.connect(endpoint)
    _ = try await socket.receive()
    return socket
}

struct NotifyTests {
    @Test func theServerAnnouncesTheNotifications() async throws {
        let env = try await Env()
        try await env.run { client in
            let features = try await client.execute(uri: "/dav/", method: .options, headers: bearer(writeSecret)) {
                $0.headers[Self.features]
            }
            #expect(features == "changes, notify, delete-if-empty")
        }
    }

    private static let features = HTTPField.Name("X-Note62-Features")!

    @Test func aChangeIsToldWithTheCursorAndNothingElse() async throws {
        let env = try await Env()
        try await live(env) { client, port in
            let connector = TestChangeConnector()
            let socket = try await connector.connect(endpoint(port))
            let hello = try object(try await socket.receive())
            #expect(hello["event"] == "hello")
            #expect(hello["cursor"] == (await env.server.services[0].changes.cursor))

            #expect(try await put(client, "Tajná změna.md", "x") == .created)
            let changed = try await socket.receive()
            let message = try object(changed)
            #expect(message["event"] == "changed")
            #expect(message["cursor"] != hello["cursor"])
            #expect(Set(message.keys) == ["event", "cursor"])
            #expect(!changed.contains("Tajná"))
            socket.close()
        }
    }

    @Test func theTokenOfTheSyncClientIsEnoughAndAReadTokenToo() async throws {
        let env = try await Env()
        try await live(env) { _, port in
            let connector = TestChangeConnector()
            for secret in [writeSecret, readSecret] {
                let socket = try await open(connector, endpoint(port, token: secret))
                socket.close()
            }
            // Basic with the token as the password, as the WebDAV clients send it.
            let basic = "Basic " + Data("me:\(writeSecret)".utf8).base64EncodedString()
            var request = endpoint(port)
            request.headers["Authorization"] = basic
            let socket = try await open(connector, request)
            socket.close()
        }
    }

    @Test func noLoginAWrongOneAndATokenOfAnotherScopeAreRefused() async throws {
        let env = try await Env { configuration in
            configuration.tokens.append(
                AccessToken(name: "agent", secret: agentSecret, permission: .write, scopes: [.mcp]))
        }
        try await live(env) { client, port in
            let connector = TestChangeConnector()
            for token in [nil, "wrong-secret-0123456789abcdefg", agentSecret] {
                let socket = try await connector.connect(endpoint(port, token: token))
                await #expect(throws: SyncAdapterError.self) { _ = try await socket.receive() }
                socket.close()
            }
            // The same address by plain HTTP: the usual answers.
            let withoutLogin = try await client.execute(uri: "/dav/.note62d/notify", method: .get) { $0.status }
            #expect(withoutLogin == .unauthorized)
            let plain = try await client.execute(
                uri: "/dav/.note62d/notify", method: .get, headers: bearer(writeSecret)
            ) { $0.status }
            #expect(plain.code == 426)
        }
    }

    @Test func theLimitOfConnectionsComesFromTheConfiguration() async throws {
        let env = try await Env { $0.limits.notifyConnectionsPerToken = 2 }
        try await live(env) { _, port in
            let connector = TestChangeConnector()
            let first = try await open(connector, endpoint(port))
            let second = try await open(connector, endpoint(port))
            let refused = try await connector.connect(endpoint(port))
            await #expect(throws: SyncAdapterError.self) { _ = try await refused.receive() }
            refused.close()
            first.close()
            second.close()
        }
    }

    @Test func aHandshakeFromAnotherOriginIsRefusedEvenWithTheRightLogin() async throws {
        let env = try await Env()
        try await live(env) { client, _ in
            func handshake(origin: String?) async throws -> Int {
                var headers = bearer(writeSecret)
                headers[.connection] = "Upgrade"
                headers[.upgrade] = "websocket"
                headers[HTTPField.Name("Sec-WebSocket-Version")!] = "13"
                headers[HTTPField.Name("Sec-WebSocket-Key")!] = "dGhlIHNhbXBsZSBub25jZQ=="
                if let origin { headers[.origin] = origin }
                return try await client.execute(uri: "/dav/.note62d/notify", method: .get, headers: headers) {
                    $0.status.code
                }
            }
            // A page of another site (the browser would add the Basic credentials it holds for this server).
            let foreign = try await handshake(origin: "https://evil.example")
            #expect(foreign != 101)
            // A handshake without `Origin` (the app, a command line client) is let through: the URLSession test below.
        }
    }

    @Test func aServerWithoutWebDAVHasNoNotifications() async throws {
        let env = try await Env { $0.davEnabled = false }
        try await live(env) { _, port in
            let socket = try await TestChangeConnector().connect(endpoint(port))
            await #expect(throws: SyncAdapterError.self) { _ = try await socket.receive() }
            socket.close()
        }
    }

    @Test func aTokenHasALimitedNumberOfConnections() async throws {
        let env = try await Env()
        try await live(env) { client, port in
            let connector = TestChangeConnector()
            var sockets: [any ChangeSocket] = []
            for _ in 0..<NotifyEndpoint.connectionsPerToken {
                sockets.append(try await open(connector, endpoint(port)))
            }
            // Another token has its own places.
            let other = try await open(connector, endpoint(port, token: readSecret))
            other.close()

            let refused = try await connector.connect(endpoint(port))
            await #expect(throws: SyncAdapterError.self) { _ = try await refused.receive() }
            refused.close()
            let status = try await client.execute(
                uri: "/dav/.note62d/notify", method: .get, headers: bearer(writeSecret)
            ) {
                $0.status
            }
            #expect(status.code == 429)

            // A place that is given back is free again.
            sockets.removeFirst().close()
            try await eventually("the place was not given back") {
                let socket = try await connector.connect(endpoint(port))
                defer { socket.close() }
                return (try? await socket.receive()) != nil
            }
            for socket in sockets { socket.close() }
        }
    }

    @Test func aPathTheSyncClientMayNotSeeIsNeverToldAbout() async throws {
        let env = try await Env()
        try await live(env) { client, port in
            let socket = try await open(TestChangeConnector(), endpoint(port))
            let service = env.server.services[0]
            let before = await service.changes.cursor
            // A write into an excluded folder is refused and leaves no trace in the log.
            #expect(try await put(client, "Private/Nová.md", "x") == .forbidden)
            #expect(await service.changes.cursor == before)
            #expect(try await put(client, "Veřejná.md", "x") == .created)
            let message = try object(try await socket.receive())
            #expect(message["event"] == "changed")
            #expect(message["cursor"] == (await service.changes.cursor))
            socket.close()
        }
    }

    @Test func aBurstOfChangesEndsWithTheLatestCursor() async throws {
        let env = try await Env()
        try await live(env) { client, port in
            let socket = try await open(TestChangeConnector(), endpoint(port))
            for index in 0..<20 { #expect(try await put(client, "n\(index).md", "x") == .created) }
            let latest = await env.server.services[0].changes.cursor
            var last = ""
            while last != latest {
                last = try object(try await socket.receive())["cursor"] ?? ""
            }
            socket.close()
        }
    }

    @Test func everyVaultHasItsOwnNotifications() async throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("note62d-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let one = base.appendingPathComponent("one")
        let two = base.appendingPathComponent("two")
        try Env.write(one, "a.md", "a")
        try Env.write(two, "b.md", "b")
        _ = try Vault.open(at: one)
        _ = try Vault.open(at: two)
        var configuration = ServerConfiguration(
            vaults: [
                VaultConfiguration(name: "one", path: one.path, indexDirectory: base.appendingPathComponent("i1").path),
                VaultConfiguration(name: "two", path: two.path, indexDirectory: base.appendingPathComponent("i2").path),
            ])
        configuration.davEnabled = true
        configuration.allowedOrigins = ["ws://localhost"]
        configuration.tokens = [
            AccessToken(name: "both", secret: writeSecret, permission: .write, vaults: ["one", "two"], scopes: [.dav]),
            AccessToken(name: "one", secret: readSecret, permission: .write, vaults: ["one"], scopes: [.dav]),
        ]
        let server = try NoteServer(configuration: configuration, log: { _ in })
        try await server.synchronize()
        try await server.makeApplication().test(.live) { client in
            let port = try #require(client.port)
            let connector = TestChangeConnector()
            let first = try await open(connector, endpoint(port, path: "/v/one/dav/.note62d/notify"))
            let second = try await open(connector, endpoint(port, path: "/v/two/dav/.note62d/notify"))
            // A token of one vault is refused at the other.
            let refused = try await connector.connect(
                endpoint(port, token: readSecret, path: "/v/two/dav/.note62d/notify"))
            await #expect(throws: SyncAdapterError.self) { _ = try await refused.receive() }

            let status = try await client.execute(
                uri: "/v/two/dav/new.md", method: .put, headers: bearer(writeSecret), body: ByteBuffer(string: "x")
            ) { $0.status }
            #expect(status == .created)
            #expect(try object(try await second.receive())["event"] == "changed")
            // The other vault heard nothing: its next message is its own change.
            _ = try await client.execute(
                uri: "/v/one/dav/mine.md", method: .put, headers: bearer(writeSecret), body: ByteBuffer(string: "x")
            ) { $0.status }
            let message = try object(try await first.receive())
            #expect(message["cursor"] == (await server.services[0].changes.cursor))
            first.close()
            second.close()
        }
    }
}

/// The handshake of the WebSocket is a request like the others: it is counted, locked out and measured.
struct NotifyLimitsTests {
    @Test func wrongSecretsOnTheUpgradeAreCountedAndLockTheClient() async throws {
        let env = try await Env(adjust: { $0.rateLimit.failedLogins = 3 }, hooks: testPeer)
        try await live(env) { client, port in
            let connector = TestChangeConnector()
            let peer = "203.0.113.50"
            for _ in 0..<3 {
                let socket = try await connector.connect(
                    endpoint(port, token: "wrong-secret-0123456789abcdefg", peer: peer))
                await #expect(throws: SyncAdapterError.self) { _ = try await socket.receive() }
                socket.close()
            }
            // The same client is locked on the plain HTTP side too (a wrong secret is 429, and not counted).
            try #expect(
                await mcpCall(client, secret: "wrong-wrong-wrong-wrong-0", from: peer).status == .tooManyRequests)
            // A valid secret passes the lockout, on the upgrade as well.
            let socket = try await open(connector, endpoint(port, peer: peer))
            socket.close()
            // Another client is not locked.
            try #expect(
                await mcpCall(client, secret: "wrong-wrong-wrong-wrong-0", from: "203.0.113.51").status == .unauthorized
            )
            // The requests are in the metrics (counts only).
            let text = env.server.metrics.render(vaults: [], tracked: env.server.limiter.tracked, version: "t")
            #expect(text.contains("endpoint=\"dav\""))
        }
    }

    @Test func theUpgradeTakesFromTheBucketOfTheToken() async throws {
        let env = try await Env(adjust: { $0.rateLimit.davRequestsPerMinute = 2 }, hooks: testPeer)
        try await live(env) { _, port in
            let connector = TestChangeConnector()
            let first = try await open(connector, endpoint(port))
            let second = try await open(connector, endpoint(port))
            let third = try await connector.connect(endpoint(port))
            await #expect(throws: SyncAdapterError.self) { _ = try await third.receive() }
            first.close()
            second.close()
            third.close()
        }
    }
}

import Foundation
import HummingbirdTesting
import NIOCore
import NIOPosix
import Testing

@testable import Note62dKit

/// A connection that sends nothing, closed by the test itself after `limit` so that a failing test ends.
private func silentConnection(
    port: Int, limit: Duration = .seconds(10)
) async throws -> (any Channel, Task<Void, any Error>) {
    let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .connect(host: "localhost", port: port).get()
    let fallback = Task {
        try await Task.sleep(for: limit)
        try await channel.close()
    }
    return (channel, fallback)
}

@Suite struct FirstRequestTests {
    @Test("a connection that never sent a request does not keep the server from stopping")
    func stopping() async throws {
        let env = try await Env()
        let clock = ContinuousClock()
        let started = clock.now
        let held = LineBox()
        try await env.live { port in
            let (_, fallback) = try await silentConnection(port: port)
            held.add("connected")
            // Long enough for the server to have accepted it.
            try await Task.sleep(for: .milliseconds(200))
            _ = fallback
        }
        #expect(held.lines == ["connected"])
        #expect(clock.now - started < .seconds(8))
    }

    @Test("a connection that sends no request is closed after a while, one with a request stays")
    func timeout() async throws {
        let env = try await Env(hooks: hooks)
        let clock = ContinuousClock()
        try await env.server.makeApplication().testLive { client in
            // The connection of the test client: its request comes at once, later ones after any time.
            #expect(try await client.execute(uri: "/healthz", method: .get).status == .ok)
            let port = try #require(client.port)
            let started = clock.now
            let (channel, fallback) = try await silentConnection(port: port)
            defer { fallback.cancel() }
            try await channel.closeFuture.get()
            #expect(clock.now - started < .seconds(8))

            // Half a request is no request.
            let (partial, second) = try await silentConnection(port: port)
            defer { second.cancel() }
            let again = clock.now
            try await partial.writeAndFlush(ByteBuffer(string: "GET /healthz HTTP/1.1\r\n"))
            try await partial.closeFuture.get()
            #expect(clock.now - again < .seconds(8))

            // The one that has made a request is still open, long after the time.
            #expect(try await client.execute(uri: "/healthz", method: .get).status == .ok)
        }
    }

    @Test("an open WebSocket is not cut by the time for the first request")
    func webSocket() async throws {
        let env = try await Env.withAgent(hooks: hooks)
        try await env.live { port in
            try await connectAgent(port: port) { link in
                _ = try await link.next()
                try await Task.sleep(for: .milliseconds(2_000))
                try await link.begin()
            }
        }
    }

    private var hooks: NoteServer.Hooks {
        var hooks = NoteServer.Hooks()
        hooks.firstRequestTimeout = .seconds(1)
        return hooks
    }
}

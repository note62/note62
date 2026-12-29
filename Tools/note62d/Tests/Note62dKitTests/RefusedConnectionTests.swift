import AgentKit
import Crypto
import Foundation
import NIOCore
import NIOPosix
import Testing

@testable import Note62dKit

/// A refused connection whose close and end reach the client together with the answer to the upgrade (issue #1526).
///
/// The server closes a refused connection a moment after the upgrade. A client that is held up for longer finds the
/// answer, the close and the end of the connection waiting at once. The WebSocket client of these tests then never
/// learns about the end: it takes up the WebSocket one step after it read the answer, and the end came in between. It
/// is not the close that gets lost, without the end the client reads it.
@Suite struct RefusedConnectionTests {
    @Test(.timeLimit(.minutes(1))) func aConnectionThatEndedDuringTheUpgradeIsMadeAgain() async throws {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let server = try await RefusingServer(code: 1013, holding: group.next(), first: 2)

        // One attempt waits for an end that it has already missed.
        await #expect(throws: TestFailure.self) {
            try await connectRefused(port: server.port, attempts: 1, on: group)
        }
        // The first attempt of these is like that as well, the second one is not.
        let code = try await connectRefused(port: server.port, on: group)
        #expect(code == 1013)
        #expect(server.connections >= 3)

        try await server.stop()
        try await group.shutdownGracefully()
    }

    #if canImport(Darwin)
    /// The client of the app reads the code also when the close and the end come with the answer.
    @Test(.timeLimit(.minutes(1))) func theClientOfTheAppSeesTheRefusal() async throws {
        let server = try await RefusingServer(code: ACPCloseCode.unauthorized)
        let connector = URLSessionACPRemoteSocketConnector()
        let url = try #require(URL(string: "ws://localhost:\(server.port)/.note62d/acp"))
        for _ in 0..<20 {
            let socket = try await connector.connect(ACPRemoteRequest(url: url), maxMessageBytes: 1024)
            await #expect(throws: ACPRemoteSocketError.closed(code: 4401)) { _ = try await socket.receive() }
        }
        try await server.stop()
    }
    #endif
}

/// Answers every upgrade and closes the connection with `code` in the same write, and ends it. The first connections
/// are served while the event loop of the client is held, so the client finds everything at once.
private final class RefusingServer: Sendable {
    private let channel: any Channel
    private let count: Counter
    let port: Int

    var connections: Int { count.value }

    init(
        code: UInt16, holding loop: (any EventLoop)? = nil, first held: Int = 0
    ) async throws {
        let count = Counter()
        self.count = count
        channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(
                        Handler { answer in
                            let hold = count.next() <= held ? loop : nil
                            Task { await Self.refuse(channel, answer, code: code, holding: hold) }
                        })
                }
            }
            .bind(host: "localhost", port: 0).get()
        port = try #require(channel.localAddress?.port)
    }

    func stop() async throws { try await channel.close() }

    private static func refuse(
        _ channel: any Channel, _ answer: ByteBuffer, code: UInt16, holding loop: (any EventLoop)?
    ) async {
        let release = DispatchSemaphore(value: 0)
        if let loop {
            await withCheckedContinuation { held in
                loop.execute {
                    held.resume()
                    release.wait()
                }
            }
        }
        var bytes = answer
        bytes.writeBytes([0x88, 0x02])  // a close frame with a code and no reason
        bytes.writeInteger(code)
        try? await channel.writeAndFlush(bytes)
        try? await channel.close(mode: .output)
        release.signal()
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var number = 0
        var value: Int { lock.withLock { number } }
        func next() -> Int {
            lock.withLock {
                number += 1
                return number
            }
        }
    }

    /// Reads the request and passes on the answer to it.
    private final class Handler: ChannelInboundHandler {
        typealias InboundIn = ByteBuffer
        private let onRequest: (ByteBuffer) -> Void
        private var request = ""

        init(_ onRequest: @escaping (ByteBuffer) -> Void) { self.onRequest = onRequest }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let answered = request.contains("\r\n\r\n")
            request += String(buffer: unwrapInboundIn(data))
            guard !answered, request.contains("\r\n\r\n") else { return }
            let name = "sec-websocket-key:"
            let line = request.components(separatedBy: "\r\n").first { $0.lowercased().hasPrefix(name) } ?? ""
            let key = line.dropFirst(name.count).trimmingCharacters(in: .whitespaces)
            let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
            onRequest(
                ByteBuffer(
                    string: "HTTP/1.1 101 Switching Protocols\r\nconnection: upgrade\r\nupgrade: websocket\r\n"
                        + "sec-websocket-accept: \(Data(digest).base64EncodedString())\r\n\r\n"))
        }
    }
}

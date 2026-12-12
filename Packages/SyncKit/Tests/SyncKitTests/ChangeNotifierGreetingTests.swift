import Foundation
import Testing

@testable import SyncKit

/// A socket the test feeds; `close()` ends the read.
private final class FeedSocket: ChangeSocket, @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<String, any Error>.Continuation
    private var iterator: AsyncThrowingStream<String, any Error>.AsyncIterator

    init() {
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        self.continuation = continuation
        iterator = stream.makeAsyncIterator()
    }

    func send(_ text: String) { continuation.yield(text) }

    func receive() async throws -> String {
        var local = lock.withLock { iterator }
        defer { lock.withLock { iterator = local } }
        guard let text = try await local.next() else { throw SyncAdapterError.network("closed") }
        return text
    }

    func ping() async throws {}
    func close() { continuation.finish() }
}

private final class FeedConnector: ChangeSocketConnector, @unchecked Sendable {
    private let lock = NSLock()
    private let socket: FeedSocket
    private var count = 0

    init(_ socket: FeedSocket) { self.socket = socket }

    var attempts: Int { lock.withLock { count } }

    func connect(_ endpoint: NotificationEndpoint) async throws -> any ChangeSocket {
        lock.withLock { count += 1 }
        return socket
    }
}

/// Lets a task wait until another one opens it.
private actor Latch {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

/// The notifier sleeps for real here (the ping every 30 s, the pause of the backoff): a sleep that returns at once would
/// make the ping loop spin without ever suspending and starve the other tests of their threads.
@Suite(.timeLimit(.minutes(1))) struct ChangeNotifierGreetingTests {
    private static let endpoint = NotificationEndpoint(url: URL(string: "wss://sync.example/dav/.note62d/notify")!)

    @Test func theGreetingCarriesTheCursorForWhoAsksForIt() async throws {
        let socket = FeedSocket()
        let notifier = ChangeNotifier(
            endpoint: { Self.endpoint }, connector: FeedConnector(socket))
        let (stream, continuation) = AsyncStream<ChangeNotifier.Event>.makeStream()
        let watching = Task { await notifier.watch(greetings: true) { continuation.yield($0) } }
        var events = stream.makeAsyncIterator()
        socket.send(#"{"event":"hello","cursor":"e:7"}"#)
        #expect(await events.next() == .greeting(cursor: "e:7"))
        socket.send(#"{"event":"changed","cursor":"e:8"}"#)
        #expect(await events.next() == .changed)
        // The watch ends (and the socket with it) when its task is cancelled: the caller can wait for the end.
        watching.cancel()
        await watching.value
    }

    @Test func aStopWhileTheEndpointIsBeingAskedForOpensNoConnection() async throws {
        let connector = FeedConnector(FeedSocket())
        let asked = Latch()
        let answer = Latch()
        let notifier = ChangeNotifier(
            endpoint: {
                await asked.open()
                await answer.wait()
                return Self.endpoint
            }, connector: connector)
        let watching = Task { await notifier.watch { _ in } }
        await asked.wait()
        // The endpoint (the credentials of the old account) does not react to the cancellation.
        watching.cancel()
        await answer.open()
        await watching.value
        #expect(connector.attempts == 0)
    }
}

import Foundation
import Testing

@testable import SyncKit

/// A socket the test drives: it says what `receive` returns and whether the pings are answered.
private final class ScriptedSocket: ChangeSocket, @unchecked Sendable {
    private let messages: AsyncThrowingStream<String, any Error>
    private let continuation: AsyncThrowingStream<String, any Error>.Continuation
    private let lock = NSLock()
    private var iterator: AsyncThrowingStream<String, any Error>.AsyncIterator
    private var closed = false
    var pingFails = false
    private var pingCount = 0

    init() {
        let (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        messages = stream
        self.continuation = continuation
        iterator = stream.makeAsyncIterator()
    }

    func send(_ text: String) { continuation.yield(text) }
    func fail() { continuation.finish(throwing: SyncAdapterError.network("cut")) }
    var isClosed: Bool { lock.withLock { closed } }
    var pings: Int { lock.withLock { pingCount } }

    func receive() async throws -> String {
        var local = lock.withLock { iterator }
        defer { lock.withLock { iterator = local } }
        guard let text = try await local.next() else { throw SyncAdapterError.network("closed") }
        return text
    }

    func ping() async throws {
        lock.withLock { pingCount += 1 }
        if lock.withLock({ pingFails }) { throw SyncAdapterError.network("no pong") }
    }

    func close() {
        lock.withLock { closed = true }
        continuation.finish()
    }
}

/// Hands out the sockets of a list, one per connection; a connection beyond the list fails.
private final class ScriptedConnector: ChangeSocketConnector, @unchecked Sendable {
    private let lock = NSLock()
    private var sockets: [ScriptedSocket]
    private(set) var endpoints: [NotificationEndpoint] = []
    var attempts = 0
    private var arrivals: [CheckedContinuation<Void, Never>] = []
    private var arrived = 0

    init(_ sockets: [ScriptedSocket]) { self.sockets = sockets }

    func connect(_ endpoint: NotificationEndpoint) async throws -> any ChangeSocket {
        let socket: ScriptedSocket? = lock.withLock {
            endpoints.append(endpoint)
            attempts += 1
            return sockets.isEmpty ? nil : sockets.removeFirst()
        }
        guard let socket else { throw SyncAdapterError.network("refused") }
        return socket
    }
}

/// Counts the pauses of the notifier and lets the tests wait for one without a clock.
private actor Pauses {
    private(set) var values: [TimeInterval] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func record(_ seconds: TimeInterval) {
        values.append(seconds)
        for waiter in waiters where values.count >= waiter.0 { waiter.1.resume() }
        waiters.removeAll { values.count >= $0.0 }
    }

    func waitFor(_ count: Int) async {
        if values.count >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}

@Suite struct ChangeNotifierTests {
    private static let endpoint = NotificationEndpoint(
        url: URL(string: "wss://sync.example/v/main/dav/.note62d/notify")!, headers: ["Authorization": "Bearer t"])
    private static let hello = #"{"event":"hello","cursor":"e:1"}"#
    private static let changed = #"{"event":"changed","cursor":"e:2"}"#

    /// Pauses: the pings wait for ever (until the task ends), every other pause returns at once.
    private static func sleeper(_ pauses: Pauses) -> @Sendable (TimeInterval) async -> Void {
        { seconds in
            if seconds == 30 {
                try? await Task.sleep(for: .seconds(3600))
            } else {
                await pauses.record(seconds)
            }
        }
    }

    private func notifier(
        _ connector: ScriptedConnector, _ pauses: Pauses, poll: (@Sendable () async throws -> String?)? = nil,
        options: ChangeNotifier.Options = ChangeNotifier.Options()
    ) -> ChangeNotifier {
        ChangeNotifier(
            endpoint: { Self.endpoint }, connector: connector, poll: poll, options: options,
            sleep: Self.sleeper(pauses), random: { 0 })
    }

    @Test func aChangeMessageIsAnEventAndTheGreetingIsNot() async throws {
        let socket = ScriptedSocket()
        let connector = ScriptedConnector([socket])
        var events = notifier(connector, Pauses()).events().makeAsyncIterator()
        socket.send(Self.hello)
        socket.send(Self.changed)
        #expect(await events.next() == .changed)
        socket.send(#"{"event":"changed","cursor":"e:3"}"#)
        #expect(await events.next() == .changed)
        #expect(connector.endpoints.first?.headers["Authorization"] == "Bearer t")
    }

    @Test func aMessageThatIsNotOurs() async throws {
        let socket = ScriptedSocket()
        var events = notifier(ScriptedConnector([socket]), Pauses()).events().makeAsyncIterator()
        socket.send("not json")
        socket.send(#"{"something":"else"}"#)
        socket.send(Self.changed)
        #expect(await events.next() == .changed)
    }

    @Test func aBrokenConnectionIsOpenedAgainAndSaysChangesMayBeMissed() async throws {
        let first = ScriptedSocket()
        let second = ScriptedSocket()
        let pauses = Pauses()
        var events = notifier(ScriptedConnector([first, second]), pauses).events().makeAsyncIterator()
        first.send(Self.hello)
        first.fail()
        await pauses.waitFor(1)
        second.send(Self.hello)
        #expect(await events.next() == .reconnected)
        second.send(Self.changed)
        #expect(await events.next() == .changed)
        #expect(first.isClosed)
    }

    @Test func thePauseDoublesUpToTheMaximumAndGetsJitter() async throws {
        let pauses = Pauses()
        var options = ChangeNotifier.Options()
        options.backoffBase = 1
        options.backoffMax = 8
        let connector = ScriptedConnector([])  // nothing can connect
        let stream = notifier(connector, pauses, options: options).events()
        await pauses.waitFor(6)
        _ = stream
        #expect(await pauses.values.prefix(6) == [1, 2, 4, 8, 8, 8])
        let jittered = ChangeNotifier(
            endpoint: { Self.endpoint }, connector: connector, options: options, random: { 1 })
        // With the largest random part the pause is half of the full one.
        #expect(jittered.delay(afterFailures: 3) == 2)
        #expect(jittered.delay(afterFailures: 30) == 4)
    }

    @Test func aConnectionWithoutAnswerToThePingIsDropped() async throws {
        let first = ScriptedSocket()
        first.pingFails = true
        let second = ScriptedSocket()
        let pauses = Pauses()
        var options = ChangeNotifier.Options()
        options.pingInterval = 5
        let notifier = ChangeNotifier(
            endpoint: { Self.endpoint }, connector: ScriptedConnector([first, second]), options: options,
            sleep: { seconds in
                if seconds == 5 {
                    await Task.yield()
                } else {
                    await pauses.record(seconds)
                }
            }, random: { 0 })
        let stream = notifier.events()
        await pauses.waitFor(1)
        #expect(first.pings >= 1 && first.isClosed)
        _ = stream
    }

    @Test func whileThereIsNoConnectionTheCursorIsAskedFor() async throws {
        let cursors = CursorSource(["e:1", "e:1", "e:2"])
        let pauses = Pauses()
        var options = ChangeNotifier.Options()
        options.pollInterval = 0
        var events = notifier(ScriptedConnector([]), pauses, poll: { await cursors.next() }, options: options)
            .events().makeAsyncIterator()
        // The first answer is only remembered, the second is the same, the third differs.
        #expect(await events.next() == .changed)
        #expect(await pauses.values.count >= 3)
    }

    @Test func stoppingTheStreamClosesTheSocket() async throws {
        let socket = ScriptedSocket()
        let connector = ScriptedConnector([socket])
        var events: AsyncStream<ChangeNotifier.Event>? = notifier(connector, Pauses()).events()
        var iterator = events?.makeAsyncIterator()
        socket.send(Self.changed)
        #expect(await iterator?.next() == .changed)
        iterator = nil
        events = nil
        // The consumer is gone: the task ends and closes the connection (waits for it, no fixed time).
        for _ in 0..<1000 where !socket.isClosed { try await Task.sleep(for: .milliseconds(10)) }
        #expect(socket.isClosed)
    }

    @Test func theEndpointIsAskedForBeforeEveryConnection() async throws {
        let counter = Counter()
        let pauses = Pauses()
        let notifier = ChangeNotifier(
            endpoint: {
                await counter.bump()
                return Self.endpoint
            }, connector: ScriptedConnector([]), sleep: Self.sleeper(pauses), random: { 0 })
        let stream = notifier.events()
        await pauses.waitFor(3)
        _ = stream
        #expect(await counter.value >= 3)
    }
}

private actor CursorSource {
    private var values: [String]
    init(_ values: [String]) { self.values = values }
    func next() -> String? { values.isEmpty ? "e:2" : values.removeFirst() }
}

private actor Counter {
    private(set) var value = 0
    func bump() { value += 1 }
}

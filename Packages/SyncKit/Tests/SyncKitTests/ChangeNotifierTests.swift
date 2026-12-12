import Foundation
import Testing

@testable import SyncKit

/// A socket that ends a read or a ping only when it is closed, as `URLSessionWebSocketTask` does: the cancellation of
/// the task that waits on it changes nothing.
private final class StubbornSocket: ChangeSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [CheckedContinuation<String, any Error>] = []
    private var closed = false
    var pingFails = false
    private(set) var pingCount = 0

    var isClosed: Bool { lock.withLock { closed } }

    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let closedNow = lock.withLock { () -> Bool in
                if !closed { waiting.append(continuation) }
                return closed
            }
            if closedNow { continuation.resume(throwing: SyncAdapterError.network("closed")) }
        }
    }

    func ping() async throws {
        lock.withLock { pingCount += 1 }
        if lock.withLock({ pingFails }) { throw SyncAdapterError.network("no pong") }
    }

    func close() {
        let reads = lock.withLock { () -> [CheckedContinuation<String, any Error>] in
            closed = true
            defer { waiting = [] }
            return waiting
        }
        for read in reads { read.resume(throwing: SyncAdapterError.network("closed")) }
    }
}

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
    private var sockets: [any ChangeSocket]
    private(set) var endpoints: [NotificationEndpoint] = []
    var attempts = 0
    private var arrivals: [(Int, CheckedContinuation<Void, Never>)] = []

    init(_ sockets: [any ChangeSocket]) { self.sockets = sockets }

    func connect(_ endpoint: NotificationEndpoint) async throws -> any ChangeSocket {
        let socket: (any ChangeSocket)? = lock.withLock {
            endpoints.append(endpoint)
            attempts += 1
            return sockets.isEmpty ? nil : sockets.removeFirst()
        }
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            let done = arrivals.filter { attempts >= $0.0 }.map(\.1)
            arrivals.removeAll { attempts >= $0.0 }
            return done
        }
        for waiter in ready { waiter.resume() }
        guard let socket else { throw SyncAdapterError.network("refused") }
        return socket
    }

    /// Returns when the notifier has asked for the `count`th connection (no clock).
    func waitFor(_ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock { () -> Bool in
                if attempts >= count { return true }
                arrivals.append((count, continuation))
                return false
            }
            if ready { continuation.resume() }
        }
    }
}

/// `take()` is true once, for the first caller only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false

    func take() -> Bool {
        lock.withLock {
            defer { taken = true }
            return !taken
        }
    }
}

/// Counts the pauses of the notifier and lets the tests wait for one without a clock.
private actor Pauses {
    private(set) var values: [TimeInterval] = []
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    @discardableResult
    func record(_ seconds: TimeInterval) -> Int {
        values.append(seconds)
        for waiter in waiters where values.count >= waiter.0 { waiter.1.resume() }
        waiters.removeAll { values.count >= $0.0 }
        return values.count
    }

    /// The stub pauses of a notifier: the first `limit` return at once, every later one waits until the notifier
    /// task ends. A pause that always returned at once would make the notifier (nothing connects, or every
    /// connection ends) spin without ever suspending, and a few of those fill the whole thread pool of a small
    /// machine, so the tests that wait for their end never get to run.
    func pause(_ seconds: TimeInterval, limit: Int = 20) async {
        if record(seconds) > limit { await Pauses.park() }
    }

    /// Waits until the task is cancelled (the notifier task ends with the test).
    static func park() async {
        try? await Task.sleep(for: .seconds(3600))
    }

    func waitFor(_ count: Int) async {
        if values.count >= count { return }
        await withCheckedContinuation { waiters.append((count, $0)) }
    }
}

@Suite(.timeLimit(.minutes(1))) struct ChangeNotifierTests {
    private static let endpoint = NotificationEndpoint(
        url: URL(string: "wss://sync.example/v/main/dav/.note62d/notify")!, headers: ["Authorization": "Bearer t"])
    private static let hello = #"{"event":"hello","cursor":"e:1"}"#
    private static let changed = #"{"event":"changed","cursor":"e:2"}"#

    /// Pauses: the pings wait for ever (until the task ends), the first pauses of the backoff return at once and
    /// the later ones wait too (see `Pauses.pause`).
    private static func sleeper(_ pauses: Pauses) -> @Sendable (TimeInterval) async -> Void {
        { seconds in
            if seconds == 30 {
                await Pauses.park()
            } else {
                await pauses.pause(seconds)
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
        let firstPing = Once()
        let notifier = ChangeNotifier(
            endpoint: { Self.endpoint }, connector: ScriptedConnector([first, second]), options: options,
            sleep: { seconds in
                if seconds == 5 {
                    // Only the first ping comes at once (it fails); the one on the next connection waits.
                    if !firstPing.take() { await Pauses.park() }
                } else {
                    await pauses.pause(seconds)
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

    @Test func stoppingClosesASocketThatIgnoresTheCancellation() async throws {
        let socket = StubbornSocket()
        let connector = ScriptedConnector([socket])
        var events: AsyncStream<ChangeNotifier.Event>? = notifier(connector, Pauses()).events()
        var iterator = events?.makeAsyncIterator()
        // The connection is open and the notifier waits in a read that only `close()` can end.
        await connector.waitFor(1)
        iterator = nil
        events = nil
        for _ in 0..<1000 where !socket.isClosed { try await Task.sleep(for: .milliseconds(10)) }
        #expect(socket.isClosed)
        _ = iterator
    }

    @Test func theCursorIsAskedForInsideALongBackoff() async throws {
        let clock = Clock()
        let pauses = Pauses()
        let polls = Counter()
        var options = ChangeNotifier.Options()
        options.backoffBase = 100
        options.backoffMax = 100
        options.pollInterval = 10
        let connector = ScriptedConnector([])
        let poll: @Sendable () async throws -> String? = {
            await polls.bump()
            return "e:1"
        }
        let notifier = ChangeNotifier(
            endpoint: { Self.endpoint }, connector: connector, poll: poll, options: options,
            sleep: { seconds in
                _ = clock.tick(seconds)
                await pauses.record(seconds)
                // Parked after nine steps (one whole pause), so what was counted cannot move on.
                if await pauses.values.count >= 9 { try? await Task.sleep(for: .seconds(3600)) }
            }, random: { 0 }, now: { clock.tick(0) })
        let stream = notifier.events()
        await pauses.waitFor(9)
        _ = stream
        // Nine steps of ten seconds are one pause of the backoff: one connection try, and a poll in every step.
        #expect(connector.attempts == 1)
        #expect(await polls.value >= 8)
        #expect(await pauses.values.allSatisfy { $0 <= 10 })
    }

    @Test func aFailedPingClosesASocketWhoseReadIgnoresTheCancellation() async throws {
        let first = StubbornSocket()
        first.pingFails = true
        let second = ScriptedSocket()
        let pauses = Pauses()
        var options = ChangeNotifier.Options()
        options.pingInterval = 5
        let firstPing = Once()
        let notifier = ChangeNotifier(
            endpoint: { Self.endpoint }, connector: ScriptedConnector([first, second]), options: options,
            sleep: { seconds in
                if seconds == 5 {
                    if !firstPing.take() { await Pauses.park() }
                } else {
                    await pauses.pause(seconds)
                }
            }, random: { 0 })
        var events = notifier.events().makeAsyncIterator()
        // Without the early `close()` the group would wait for the read for ever and no pause would ever start.
        await pauses.waitFor(1)
        #expect(first.isClosed)
        second.send(Self.hello)
        #expect(await events.next() == .reconnected)
    }

    @Test func aConnectionThatEndsRightAfterTheGreetingKeepsTheBackoffGrowing() async throws {
        let sockets = (0..<3).map { _ in ScriptedSocket() }
        for socket in sockets {
            socket.send(Self.hello)
            socket.fail()
        }
        let pauses = Pauses()
        // The clock does not move: no connection lives for a ping interval.
        let notifier = ChangeNotifier(
            endpoint: { Self.endpoint }, connector: ScriptedConnector(sockets), sleep: Self.sleeper(pauses),
            random: { 0 }, now: { Date(timeIntervalSince1970: 1000) })
        let stream = notifier.events()
        await pauses.waitFor(3)
        _ = stream
        #expect(await pauses.values.prefix(3) == [1, 2, 4])
    }

    @Test func aConnectionThatLivedForAPingIntervalStartsTheBackoffOver() async throws {
        let sockets = (0..<3).map { _ in ScriptedSocket() }
        for socket in sockets {
            socket.send(Self.hello)
            socket.fail()
        }
        let pauses = Pauses()
        let clock = Clock()
        let notifier = ChangeNotifier(
            endpoint: { Self.endpoint }, connector: ScriptedConnector(sockets), sleep: Self.sleeper(pauses),
            random: { 0 }, now: { clock.tick(40) })
        let stream = notifier.events()
        await pauses.waitFor(3)
        _ = stream
        #expect(await pauses.values.prefix(3) == [1, 1, 1])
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

/// A clock that moves by a step every time it is read.
private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 1000
    func tick(_ step: TimeInterval) -> Date {
        lock.withLock {
            seconds += step
            return Date(timeIntervalSince1970: seconds)
        }
    }
}

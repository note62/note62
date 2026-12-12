import Foundation

/// The addresses of the `note62d` extensions below the vault folder (`docs/13-headless.md`).
enum DAVExtension {
    static let folder = ".note62d"
    static let changes = "changes"
    static let notify = "notify"
}

/// Where the WebSocket of the notifications is and the headers to open it with. The headers hold the credential and
/// the values of the gateway headers: secrets that never go to a description or a log.
public struct NotificationEndpoint: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var url: URL
    public var headers: [String: String]

    public init(url: URL, headers: [String: String] = [:]) {
        self.url = url
        self.headers = headers
    }

    public var description: String { "NotificationEndpoint(\(url.absoluteString), headers: \(headers.count))" }
    public var debugDescription: String { description }
}

/// One open WebSocket of the notifications.
public protocol ChangeSocket: Sendable {
    /// The next text message; throws when the connection ends or fails.
    func receive() async throws -> String
    /// Sends a ping and returns when the pong came; throws when it did not come in time or the connection is gone.
    func ping() async throws
    func close()
}

/// Opens a WebSocket. ``URLSessionChangeSocketConnector`` is the real one, the tests bring their own.
public protocol ChangeSocketConnector: Sendable {
    /// Returns when the socket is made, not when the handshake is done: a refusal is thrown by the first `receive`.
    func connect(_ endpoint: NotificationEndpoint) async throws -> any ChangeSocket
}

/// The notifications of a `note62d` vault (`docs/13-headless.md`, `notify`): a WebSocket on which the server says
/// "something changed" (and nothing else: no path, no content). The notification only makes the app run a
/// synchronization, which finds out what changed the usual way, so a lost or repeated message does no harm.
///
/// - The connection is kept alive with a ping every ``Options/pingInterval``; one without a pong is dropped.
/// - A broken connection is opened again after a pause that doubles up to ``Options/backoffMax`` (with jitter, so
///   that the devices of one vault do not come back at once).
/// - While there is no connection, the cursor of the server is asked for every ``Options/pollInterval`` (``poll``),
///   and a change of it counts as a notification.
/// - After a connection that was down is back, ``Event/reconnected`` says changes may have been missed.
public struct ChangeNotifier: Sendable {
    public enum Event: Sendable, Equatable {
        /// The server says something changed.
        case changed
        /// The connection is back after an outage: what happened meanwhile is unknown.
        case reconnected
        /// The greeting of a connection with the cursor of the server (only for ``watch(greetings:_:)``). The app
        /// compares it with the cursor it last synchronized: a change made between its last listing and this
        /// connection comes with no notification.
        case greeting(cursor: String)
    }

    /// Where the events of a run go.
    struct Emitter: Sendable {
        let yield: @Sendable (Event) -> Void
        let greetings: Bool
    }

    public struct Options: Sendable {
        public var pingInterval: TimeInterval = 30
        public var pollInterval: TimeInterval = 60
        public var backoffBase: TimeInterval = 1
        public var backoffMax: TimeInterval = 120

        public init() {}
    }

    private let endpoint: @Sendable () async throws -> NotificationEndpoint
    private let connector: any ChangeSocketConnector
    private let poll: (@Sendable () async throws -> String?)?
    private let options: Options
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let random: @Sendable () -> Double
    private let now: @Sendable () -> Date

    /// - Parameters:
    ///   - endpoint: asked for before every connection (the credential may have changed).
    ///   - poll: the cursor of the server, for the time without a connection.
    public init(
        endpoint: @escaping @Sendable () async throws -> NotificationEndpoint, connector: any ChangeSocketConnector,
        poll: (@Sendable () async throws -> String?)? = nil, options: Options = Options(),
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.endpoint = endpoint
        self.connector = connector
        self.poll = poll
        self.options = options
        self.sleep = sleep
        self.random = random
        self.now = now
    }

    /// The events, until the stream is no longer read. Reading starts the connection; the first one gives no event.
    public func events() -> AsyncStream<Event> {
        let (stream, continuation) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            await self.run(Emitter(yield: { continuation.yield($0) }, greetings: false))
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Runs the connection in the task of the caller, until it is cancelled. Unlike ``events()`` this returns only
    /// when everything the notifier did (the credentials it asked for, the connection, a request for the cursor) has
    /// ended, so whoever cancels it can wait for that before the credentials are replaced.
    public func watch(greetings: Bool = false, _ handler: @escaping @Sendable (Event) -> Void) async {
        await run(Emitter(yield: handler, greetings: greetings))
    }

    /// The pause before the `failures`th try in a row: doubling, at most ``Options/backoffMax``, shortened by up to
    /// half by a random part ("jitter").
    func delay(afterFailures failures: Int) -> TimeInterval {
        let steps = min(max(failures, 1) - 1, 20)
        let full = min(options.backoffBase * Double(1 << steps), options.backoffMax)
        return full * (1 - 0.5 * min(max(random(), 0), 1))
    }

    /// What the connection loop and its two child tasks share.
    private final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var storedCursor: String?
        private var storedFailures = 0
        private var storedWasDown = false

        var cursor: String? {
            get { lock.withLock { storedCursor } }
            set { lock.withLock { storedCursor = newValue } }
        }
        var failures: Int {
            get { lock.withLock { storedFailures } }
            set { lock.withLock { storedFailures = newValue } }
        }
        var wasDown: Bool {
            get { lock.withLock { storedWasDown } }
            set { lock.withLock { storedWasDown = newValue } }
        }

        /// The server answered on this connection. True when the connection was down before (changes may be missed).
        func serverAnswered() -> Bool {
            lock.withLock {
                defer { storedWasDown = false }
                return storedWasDown
            }
        }
    }

    private func run(_ events: Emitter) async {
        let state = State()
        var lastPoll = Date.distantPast
        while !Task.isCancelled {
            var connectedAt: Date?
            do {
                let target = try await endpoint()
                // Cancelled while the credentials were being read: no connection is opened with them.
                try Task.checkCancellation()
                let socket = try await connector.connect(target)
                connectedAt = now()
                // `close()` is the only thing that ends a read or a ping of some sockets, so it is called when this
                // task is cancelled and before the group waits for its children, never only after them.
                try await withTaskCancellationHandler {
                    try await watch(socket, state: state, events: events)
                } onCancel: {
                    socket.close()
                }
            } catch {
                // The reason is not looked at: a refusal, a timeout and a cut connection are all "try again later".
            }
            if Task.isCancelled { break }
            // A connection cut right after its greeting is not a working one: only one that lived for a whole ping
            // interval ends the series of failures (else a server that closes at once is asked twice a second).
            if let connectedAt, now().timeIntervalSince(connectedAt) >= options.pingInterval { state.failures = 0 }
            state.failures += 1
            state.wasDown = true
            // The pause is slept in steps no longer than the polling interval, and the cursor is asked for inside it:
            // with a pause of two minutes and a poll every minute, a change made meanwhile is not left for the next try.
            var remaining = delay(afterFailures: state.failures)
            while !Task.isCancelled {
                if let poll, now().timeIntervalSince(lastPoll) >= options.pollInterval {
                    lastPoll = now()
                    if let cursor = try? await poll() {
                        if let known = state.cursor, cursor != known { events.yield(.changed) }
                        state.cursor = cursor
                    }
                }
                guard remaining > 0 else { break }
                let step = poll == nil ? remaining : min(remaining, max(options.pollInterval, 1))
                await sleep(step)
                remaining -= step
            }
        }
    }

    /// Reads and pings one connection until either fails. The socket is closed before this returns or throws.
    private func watch(_ socket: any ChangeSocket, state: State, events: Emitter) async throws {
        let sleep = sleep
        let pingInterval = options.pingInterval
        try await withThrowingTaskGroup(of: Void.self) { group in
            // Whatever ends the body, the socket is closed first: a read that ignores the cancellation of its task
            // would keep the group waiting for ever.
            defer {
                socket.close()
                group.cancelAll()
            }
            group.addTask {
                var received = false
                while true {
                    let text = try await socket.receive()
                    if !received {
                        received = true
                        if state.serverAnswered() { events.yield(.reconnected) }
                    }
                    if let message = ServerMessage(text) {
                        state.cursor = message.cursor ?? state.cursor
                        if message.event == "changed" { events.yield(.changed) }
                        if message.event == "hello", events.greetings, let cursor = message.cursor {
                            events.yield(.greeting(cursor: cursor))
                        }
                    }
                }
            }
            group.addTask {
                while true {
                    await sleep(pingInterval)
                    try Task.checkCancellation()
                    try await socket.ping()
                }
            }
            _ = try await group.next()
        }
    }
}

/// What the server sends: `{"event":"hello"|"changed","cursor":"…"}`. Anything else is ignored.
struct ServerMessage {
    var event: String
    var cursor: String?

    init?(_ text: String) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
            let event = object["event"] as? String
        else { return nil }
        self.event = event
        cursor = object["cursor"] as? String
    }
}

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
        let task = Task { await self.run(continuation) }
        continuation.onTermination = { _ in task.cancel() }
        return stream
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

        /// The server answered on this connection: the failures are over. True when it was down before.
        func connectionWorks() -> Bool {
            lock.withLock {
                storedFailures = 0
                defer { storedWasDown = false }
                return storedWasDown
            }
        }
    }

    private func run(_ events: AsyncStream<Event>.Continuation) async {
        let state = State()
        var lastPoll = Date.distantPast
        while !Task.isCancelled {
            do {
                let socket = try await connector.connect(try await endpoint())
                defer { socket.close() }
                let sleep = sleep
                let pingInterval = options.pingInterval
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask {
                        var received = false
                        while true {
                            let text = try await socket.receive()
                            if !received {
                                received = true
                                if state.connectionWorks() { events.yield(.reconnected) }
                            }
                            if let message = ServerMessage(text) {
                                state.cursor = message.cursor ?? state.cursor
                                if message.event == "changed" { events.yield(.changed) }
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
                    defer { group.cancelAll() }
                    _ = try await group.next()
                }
            } catch {
                // The reason is not looked at: a refusal, a timeout and a cut connection are all "try again later".
            }
            if Task.isCancelled { break }
            state.failures += 1
            state.wasDown = true
            if let poll, now().timeIntervalSince(lastPoll) >= options.pollInterval {
                lastPoll = now()
                if let cursor = try? await poll() {
                    if let known = state.cursor, cursor != known { events.yield(.changed) }
                    state.cursor = cursor
                }
            }
            await sleep(delay(afterFailures: state.failures))
        }
        events.finish()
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

import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdWebSocket
import MCPKit
import NIOCore

/// The notifications of one vault (docs/13, the `notify` extension): a WebSocket at `<base>/dav/.note62d/notify` on
/// which the server says that something changed, and nothing else. A message carries the event (`hello` when the
/// connection is made, `changed` for every change) and the cursor of the log of changes (``ChangeLog``); never a
/// path, so a protected or excluded path cannot be told by it (the log has only the paths a client may see
/// anyway). The client answers a message by asking for the changes, the usual way.
///
/// The login is the one of WebDAV (the same tokens, the scope `dav`), checked before the connection is upgraded.
/// The number of connections of one token is limited, so a client that opens connections without end cannot take
/// the server's descriptors.
struct NotifyEndpoint: Sendable {
    /// The most connections one token may have open in one vault, unless `[limits] notify_connections_per_token` says
    /// otherwise.
    static let connectionsPerToken = WriteLimits().notifyConnectionsPerToken
    /// A connection that was allowed but never began (the client went away during the handshake) gives its place back
    /// after this long.
    static let reservationLifetime: TimeInterval = 30

    let changes: ChangeLog
    let limiter: ConnectionLimiter
    /// The shortest time between two messages: a burst of changes is one message with the latest cursor.
    var minimumInterval: Duration = .milliseconds(100)

    init(changes: ChangeLog, limit: Int = Self.connectionsPerToken) {
        self.changes = changes
        limiter = ConnectionLimiter(limit: limit)
    }

    static func message(_ event: String, cursor: String) -> String {
        let json = JSONValue.object(["event": .string(event), "cursor": .string(cursor)])
        return String(bytes: json.serialized(), encoding: .utf8) ?? "{}"
    }

    /// The answer to a plain HTTP request of the address: 429 when the token has no place left, otherwise "this is a
    /// WebSocket" (426), so a client that forgot the upgrade is told.
    func plainRequest(token: AccessToken) async -> Response {
        if await limiter.isFull(token.name) { return Response(status: HTTPResponse.Status(code: 429)) }
        var headers = HTTPFields()
        headers[.upgrade] = "websocket"
        headers[.connection] = "Upgrade"
        return Response(status: HTTPResponse.Status(code: 426), headers: headers)
    }

    /// Runs one connection until the client leaves or the task is cancelled.
    func serve(
        _ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter,
        reservation: ConnectionLimiter.Reservation
    ) async throws {
        guard await limiter.activate(reservation) else {
            try await outbound.close(.policyViolation, reason: "too many connections")
            return
        }
        defer { Task { await limiter.release(reservation) } }
        // Subscribed before the greeting, so a change between the two is not lost (at worst it is told twice).
        let cursors = await changes.subscribe()
        try await outbound.write(.text(Self.message("hello", cursor: await changes.cursor)))
        let interval = minimumInterval
        try await withThrowingTaskGroup(of: Void.self) { group in
            // The messages of the client are not used, but reading them is what answers its pings and sees it leave.
            group.addTask {
                for try await _ in inbound {}
            }
            group.addTask {
                for await cursor in cursors {
                    try await outbound.write(.text(Self.message("changed", cursor: cursor)))
                    if interval > .zero { try await Task.sleep(for: interval) }
                }
            }
            defer { group.cancelAll() }
            _ = try await group.next()
        }
    }
}

/// How many connections a token has. A place is reserved before the upgrade and taken when the connection begins.
actor ConnectionLimiter {
    struct Reservation: Sendable, Hashable {
        let id = UUID()
        let token: String
    }

    private let limit: Int
    private var pending: [Reservation: Date] = [:]
    private var active: Set<Reservation> = []

    init(limit: Int) {
        self.limit = limit
    }

    func isFull(_ token: String, now: Date = Date()) -> Bool {
        expire(now)
        return count(token) >= limit
    }

    /// A place for a connection of `token`, or `nil` when it has `limit` of them.
    func reserve(_ token: String, now: Date = Date()) -> Reservation? {
        expire(now)
        guard count(token) < limit else { return nil }
        let reservation = Reservation(token: token)
        pending[reservation] = now.addingTimeInterval(NotifyEndpoint.reservationLifetime)
        return reservation
    }

    /// The connection began. False when the place expired meanwhile.
    func activate(_ reservation: Reservation) -> Bool {
        guard pending.removeValue(forKey: reservation) != nil else { return false }
        active.insert(reservation)
        return true
    }

    func release(_ reservation: Reservation) {
        pending[reservation] = nil
        active.remove(reservation)
    }

    private func count(_ token: String) -> Int {
        pending.keys.filter { $0.token == token }.count + active.filter { $0.token == token }.count
    }

    private func expire(_ now: Date) {
        pending = pending.filter { $0.value > now }
    }
}

/// The request context of the WebSocket router: it also carries the place that was reserved for the connection from
/// the check before the upgrade to the connection itself.
struct NotifyContext: RequestContext, WebSocketRequestContext, RemoteAddressRequestContext {
    var coreContext: CoreRequestContextStorage
    let remoteAddress: SocketAddress?
    let webSocket: WebSocketHandlerReference<Self>
    let reservation = ReservationBox()
    /// What the check before the upgrade decided about a remote agent (docs/08), given to the connection.
    let agent = AdmissionBox()

    init(source: Source) {
        coreContext = .init(source: source)
        remoteAddress = source.channel.remoteAddress
        webSocket = .init()
    }

    final class AdmissionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: ACPAdmission?

        func set(_ admission: ACPAdmission) { lock.withLock { value = admission } }

        func take() -> ACPAdmission? {
            lock.withLock {
                defer { value = nil }
                return value
            }
        }
    }

    final class ReservationBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: (NotifyEndpoint, ConnectionLimiter.Reservation)?

        func set(_ endpoint: NotifyEndpoint, _ reservation: ConnectionLimiter.Reservation) {
            lock.withLock { value = (endpoint, reservation) }
        }

        func take() -> (NotifyEndpoint, ConnectionLimiter.Reservation)? {
            lock.withLock {
                defer { value = nil }
                return value
            }
        }
    }
}

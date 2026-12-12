import Foundation
import HTTPTypes
import Hummingbird
import HummingbirdTesting
import Logging
import NIOCore
import SyncKit
import WSClient

@testable import Note62dKit

/// A real WebSocket client (the one of the Hummingbird project) as the socket of the app's notifier, so the tests
/// run the same code on macOS and Linux. `ping()` only sends nothing: the keepalive of the server side is its own.
final class TestChangeSocket: ChangeSocket, @unchecked Sendable {
    private let stream: AsyncThrowingStream<String, any Error>
    private let continuation: AsyncThrowingStream<String, any Error>.Continuation
    private let lock = NSLock()
    private var iterator: AsyncThrowingStream<String, any Error>.AsyncIterator
    private var task: Task<Void, Never>?

    init() {
        (stream, continuation) = AsyncThrowingStream<String, any Error>.makeStream()
        iterator = stream.makeAsyncIterator()
    }

    func start(_ endpoint: NotificationEndpoint) {
        var headers = HTTPFields()
        for (name, value) in endpoint.headers {
            if let field = HTTPField.Name(name) { headers[field] = value }
        }
        let continuation = continuation
        let url = endpoint.url.absoluteString
        task = Task {
            do {
                try await WebSocketClient.connect(
                    url: url, configuration: .init(additionalHeaders: headers), logger: Logger(label: "test")
                ) { inbound, _, _ in
                    for try await message in inbound.messages(maxSize: 1 << 16) {
                        if case .text(let text) = message { continuation.yield(text) }
                    }
                }
                continuation.finish(throwing: SyncAdapterError.network("closed"))
            } catch {
                continuation.finish(throwing: SyncAdapterError.network("failed: \(error)"))
            }
        }
    }

    func receive() async throws -> String {
        var local = lock.withLock { iterator }
        defer { lock.withLock { iterator = local } }
        guard let text = try await local.next() else { throw SyncAdapterError.network("closed") }
        return text
    }

    func ping() async throws {}

    func close() {
        task?.cancel()
        continuation.finish()
    }
}

/// Opens ``TestChangeSocket``s; `blocked` makes every new connection fail (an outage of the network).
final class TestChangeConnector: ChangeSocketConnector, @unchecked Sendable {
    private let lock = NSLock()
    private var isBlocked = false
    private var open: [TestChangeSocket] = []

    var blocked: Bool {
        get { lock.withLock { isBlocked } }
        set { lock.withLock { isBlocked = newValue } }
    }

    func connect(_ endpoint: NotificationEndpoint) async throws -> any ChangeSocket {
        guard !blocked else { throw SyncAdapterError.network("blocked") }
        let socket = TestChangeSocket()
        socket.start(endpoint)
        lock.withLock { open.append(socket) }
        return socket
    }

    /// How many connections were made (and not cut by the test) so far.
    var openCount: Int { lock.withLock { open.count } }

    /// Cuts every connection that is open (the network goes away).
    func cutAll() {
        let sockets = lock.withLock { open }
        for socket in sockets { socket.close() }
        lock.withLock { open.removeAll() }
    }
}

/// Waits until `condition` holds, asking again and again (state, not a fixed time); fails after `seconds`.
func eventually(
    seconds: Double = 60, _ message: @autoclosure () -> String = "the condition never held",
    _ condition: @Sendable () async throws -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(20))
    }
    throw EventuallyTimeout(message: message())
}

struct EventuallyTimeout: Error, CustomStringConvertible {
    var message: String
    var description: String { message }
}

/// The first message of a connection and the ones after it, read until `count` messages came.
func messages(_ socket: any ChangeSocket, count: Int) async throws -> [String] {
    var result: [String] = []
    while result.count < count { result.append(try await socket.receive()) }
    return result
}

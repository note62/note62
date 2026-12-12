import Foundation

#if canImport(Darwin)
/// The WebSocket of the notifications over `URLSessionWebSocketTask` (macOS and iOS). Redirects are not followed
/// (a redirect means the URL is wrong, as for the requests of the adapter).
public final class URLSessionChangeSocketConnector: ChangeSocketConnector, @unchecked Sendable {
    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let session: URLSession
    private let delegate = RedirectBlocker()
    private let pongTimeout: TimeInterval

    public init(pongTimeout: TimeInterval = 15) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        // No data for this long on a connection that pings every 30 seconds: it is dead.
        configuration.timeoutIntervalForRequest = 120
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        self.pongTimeout = pongTimeout
    }

    deinit { session.invalidateAndCancel() }

    public func connect(_ endpoint: NotificationEndpoint) async throws -> any ChangeSocket {
        var request = URLRequest(url: endpoint.url)
        for (name, value) in endpoint.headers { request.setValue(value, forHTTPHeaderField: name) }
        let task = session.webSocketTask(with: request)
        task.resume()
        return Socket(task: task, pongTimeout: pongTimeout, owner: self)
    }

    private final class Socket: ChangeSocket, @unchecked Sendable {
        let task: URLSessionWebSocketTask
        let pongTimeout: TimeInterval
        /// The session is cancelled when the connector goes away, so an open socket keeps it alive.
        let owner: URLSessionChangeSocketConnector

        init(task: URLSessionWebSocketTask, pongTimeout: TimeInterval, owner: URLSessionChangeSocketConnector) {
            self.task = task
            self.pongTimeout = pongTimeout
            self.owner = owner
        }

        func receive() async throws -> String {
            while true {
                switch try await task.receive() {
                case .string(let text): return text
                case .data: continue  // the server sends text only
                @unknown default: continue
                }
            }
        }

        func ping() async throws {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                        self.task.sendPing { error in
                            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
                        }
                    }
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(self.pongTimeout))
                    // The ping callback does not react to the cancellation of the task, only to the end of the
                    // connection: without this the group would wait for a pong that never comes.
                    self.task.cancel(with: .goingAway, reason: nil)
                    throw SyncAdapterError.network("no pong")
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        }

        func close() {
            task.cancel(with: .goingAway, reason: nil)
        }
    }
}
#endif

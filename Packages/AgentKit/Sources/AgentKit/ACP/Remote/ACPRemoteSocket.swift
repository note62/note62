import Foundation

/// A WebSocket message.
public enum ACPRemoteFrame: Sendable, Equatable {
    case text(String)
    case binary(Data)
}

/// One open WebSocket to a remote agent, below the protocol. ``URLSessionACPRemoteSocketConnector`` is the real one,
/// the tests bring their own.
public protocol ACPRemoteSocket: Sendable {
    /// The next message; throws an ``ACPRemoteSocketError`` when the connection ends or fails (a refusal of the
    /// upgrade is thrown here too, by the first call).
    func receive() async throws -> ACPRemoteFrame
    func send(_ text: String) async throws
    /// Sends a ping and returns when the pong came; throws when it did not come in time or the connection is gone.
    func ping() async throws
    /// Closes the connection with the code. Safe to call more than once, from any task.
    func close(code: Int)
}

/// Opens a WebSocket.
public protocol ACPRemoteSocketConnector: Sendable {
    /// Returns when the socket is made, not when the handshake is done.
    func connect(_ request: ACPRemoteRequest, maxMessageBytes: Int) async throws -> any ACPRemoteSocket
}

#if canImport(Darwin)
/// The WebSocket of a remote agent over `URLSessionWebSocketTask` (macOS and iOS, the same as the notifications of
/// `note62d` in SyncKit). Redirects are not followed: a redirect means the address is wrong, and the token must not
/// follow it to another host. Cookies and the cache are off.
public final class URLSessionACPRemoteSocketConnector: ACPRemoteSocketConnector, @unchecked Sendable {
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
        configuration.timeoutIntervalForRequest = 120
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        self.pongTimeout = pongTimeout
    }

    deinit { session.invalidateAndCancel() }

    public func connect(_ request: ACPRemoteRequest, maxMessageBytes: Int) async throws -> any ACPRemoteSocket {
        var urlRequest = URLRequest(url: request.url)
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        let task = session.webSocketTask(with: urlRequest)
        task.maximumMessageSize = maxMessageBytes
        task.resume()
        return Socket(task: task, pongTimeout: pongTimeout, owner: self)
    }

    private final class Socket: ACPRemoteSocket, @unchecked Sendable {
        let task: URLSessionWebSocketTask
        let pongTimeout: TimeInterval
        /// The session is cancelled when the connector goes away, so an open socket keeps it alive.
        let owner: URLSessionACPRemoteSocketConnector

        init(task: URLSessionWebSocketTask, pongTimeout: TimeInterval, owner: URLSessionACPRemoteSocketConnector) {
            self.task = task
            self.pongTimeout = pongTimeout
            self.owner = owner
        }

        /// What the task says about why it ended: the status of a refused upgrade, or the close code of the server.
        /// Nothing of the request (the token) is looked at.
        private func mapped(_ error: any Error) -> any Error {
            if error is CancellationError { return error }
            if let status = (task.response as? HTTPURLResponse)?.statusCode, status != 101 {
                return ACPRemoteSocketError.handshakeRejected(status: status)
            }
            let code = task.closeCode.rawValue
            if code != 0 { return ACPRemoteSocketError.closed(code: code) }
            return ACPRemoteSocketError.failed
        }

        func receive() async throws -> ACPRemoteFrame {
            do {
                switch try await task.receive() {
                case .string(let text): return .text(text)
                case .data(let data): return .binary(data)
                @unknown default: return .binary(Data())
                }
            } catch {
                throw mapped(error)
            }
        }

        func send(_ text: String) async throws {
            do { try await task.send(.string(text)) } catch { throw mapped(error) }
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
                    // The ping callback only reacts to the end of the connection, not to the cancellation of the
                    // task: without this the group would wait for a pong that never comes.
                    self.task.cancel(with: .goingAway, reason: nil)
                    throw ACPRemoteSocketError.failed
                }
                defer { group.cancelAll() }
                _ = try await group.next()
            }
        }

        func close(code: Int) {
            task.cancel(with: URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .goingAway, reason: nil)
        }
    }
}
#endif

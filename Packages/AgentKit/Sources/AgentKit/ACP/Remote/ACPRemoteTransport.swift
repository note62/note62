import Foundation

/// How a connection ended.
enum ACPRemoteEnd: Sendable, Equatable {
    /// The application closed it (`close()`).
    case closedLocally
    /// The server revoked the token (a close with code 4401 or 4403) while the connection was open.
    case authRevoked(ACPRemoteAuthFailure)
    case failed(ACPRemoteFailure)
}

/// The messages of one open connection to a remote agent as an ``ACPTransport``: one WebSocket text message is one
/// JSON-RPC message (docs/08, "Vzdálení agenti"). It is made by the link after the server's hello; when the
/// connection drops it ends, and a new connection means a new transport (and a new ACP session).
///
/// Everything from the network is untrusted: a message over the limit ends the connection, binary and empty frames
/// are skipped (and a flood of them ends it), and the contents are checked by ``ACPConnection``.
public final class ACPRemoteTransport: ACPTransport, @unchecked Sendable {
    public let messages: AsyncThrowingStream<Data, any Error>
    private let continuation: AsyncThrowingStream<Data, any Error>.Continuation
    /// The conflicts of writes of the agent that the server reports (they are not messages of the agent and do not
    /// go into ``messages``). Ends with the connection; only the newest ``maxQueuedConflicts`` wait to be read.
    public let conflicts: AsyncStream<ACPRemoteConflict>
    private let conflictSink: AsyncStream<ACPRemoteConflict>.Continuation
    private let socket: any ACPRemoteSocket
    /// What the server said in its hello.
    public let serverInfo: ACPRemoteServerInfo
    private let maxMessageBytes: Int
    private let result = OneShot<ACPRemoteEnd>()
    private let lock = NSLock()
    private var finished: ACPRemoteEnd?
    private var tasks: [Task<Void, Never>] = []

    /// More messages than this waiting to be read end the connection (a peer that sends faster than the client
    /// reads must not fill the memory).
    static let maxQueuedMessages = 4_096
    static let maxQueuedConflicts = 256

    init(
        socket: any ACPRemoteSocket, info: ACPRemoteServerInfo, options: ACPRemoteOptions,
        sleep: @escaping @Sendable (TimeInterval) async -> Void
    ) {
        self.socket = socket
        serverInfo = info
        maxMessageBytes = options.maxMessageBytes
        let (stream, continuation) = AsyncThrowingStream<Data, any Error>.makeStream(
            bufferingPolicy: .bufferingOldest(Self.maxQueuedMessages))
        messages = stream
        self.continuation = continuation
        let (conflictStream, conflictSink) = AsyncStream<ACPRemoteConflict>.makeStream(
            bufferingPolicy: .bufferingNewest(Self.maxQueuedConflicts))
        conflicts = conflictStream
        self.conflictSink = conflictSink
        let limit = options.maxMessageBytes
        let maxIgnored = options.maxIgnoredFrames
        let reader = Task { [weak self] in
            var ignored = 0
            do {
                while true {
                    switch try await socket.receive() {
                    case .text(let text):
                        let data = Data(text.utf8)
                        if data.count > limit {
                            self?.finish(.failed(.protocolViolation), code: ACPRemoteCloseCode.messageTooBig)
                            return
                        }
                        if data.isEmpty {
                            ignored += 1
                        } else if ACPRemoteConflict.isEvent(data) {
                            // Not a message of the agent: a conflict is kept for the panel, any other event is skipped
                            // (and counts as a frame that carries no message).
                            if let conflict = ACPRemoteConflict.parse(data) {
                                conflictSink.yield(conflict)
                            } else {
                                ignored += 1
                            }
                        } else if case .dropped = continuation.yield(data) {
                            self?.finish(
                                .failed(.protocolViolation), code: ACPRemoteCloseCode.policyViolation,
                                error: .malformed("The server sent messages faster than they were read."))
                            return
                        } else {
                            // The limit counts frames in a row that carry no message.
                            ignored = 0
                        }
                    case .binary:
                        ignored += 1
                    }
                    if ignored > maxIgnored {
                        self?.finish(
                            .failed(.protocolViolation), code: ACPRemoteCloseCode.policyViolation,
                            error: .malformed("The server sent too many frames that carry no message."))
                        return
                    }
                }
            } catch {
                self?.finish(Self.end(for: error), code: ACPRemoteCloseCode.normal)
            }
        }
        let pinger = Task { [weak self] in
            while !Task.isCancelled {
                await sleep(options.pingInterval)
                if Task.isCancelled { return }
                do { try await socket.ping() } catch {
                    if !Task.isCancelled { self?.finish(.failed(.connectionLost), code: ACPRemoteCloseCode.goingAway) }
                    return
                }
            }
        }
        let alreadyOver = lock.withLock { () -> Bool in
            tasks = [reader, pinger]
            return finished != nil
        }
        // The connection may have ended before the tasks were known to `finish`.
        if alreadyOver {
            reader.cancel()
            pinger.cancel()
        }
    }

    deinit {
        let running = lock.withLock { tasks }
        for task in running { task.cancel() }
        if lock.withLock({ finished }) == nil { socket.close(code: ACPRemoteCloseCode.goingAway) }
    }

    /// The reason the connection is over, `nil` while it is open.
    var endReason: ACPRemoteEnd? { lock.withLock { finished } }

    /// Waits until the connection is over and says how.
    func waitUntilEnded() async -> ACPRemoteEnd { await result.wait() }

    static func end(for error: any Error) -> ACPRemoteEnd {
        switch error as? ACPRemoteSocketError {
        case .closed(let code?) where code == ACPRemoteCloseCode.unauthorized:
            return .authRevoked(.rejected(status: 401))
        case .closed(let code?) where code == ACPRemoteCloseCode.forbidden:
            return .authRevoked(.rejected(status: 403))
        case .closed(let code): return .failed(.closed(code: code))
        case .handshakeRejected(let status): return .failed(.rejected(status: status))
        case .failed, nil: return .failed(.connectionLost)
        }
    }

    /// Ends the connection once: closes the socket, finishes the stream and tells the link why.
    private func finish(_ end: ACPRemoteEnd, code: Int, error: ACPError? = nil) {
        let (first, running) = lock.withLock { () -> (Bool, [Task<Void, Never>]) in
            guard finished == nil else { return (false, []) }
            finished = end
            return (true, tasks)
        }
        guard first else { return }
        for task in running { task.cancel() }
        socket.close(code: code)
        conflictSink.finish()
        switch end {
        case .closedLocally:
            continuation.finish()
        case .authRevoked:
            continuation.finish(throwing: ACPError.disconnected("The server refused the token."))
        case .failed(.closed):
            continuation.finish()
        case .failed(.protocolViolation):
            continuation.finish(throwing: error ?? ACPError.lineTooLong(maxMessageBytes))
        case .failed:
            continuation.finish(throwing: ACPError.disconnected("The connection to the server was lost."))
        }
        result.resolve(end)
    }

    public func send(_ message: Data) async throws {
        guard message.count <= maxMessageBytes else { throw ACPError.lineTooLong(maxMessageBytes) }
        guard endReason == nil else { throw ACPError.disconnected("The transport is closed.") }
        guard let text = String(bytes: message, encoding: .utf8) else {
            throw ACPError.malformed("A message must be UTF-8 text.")
        }
        do {
            try await socket.send(text)
        } catch {
            finish(Self.end(for: error), code: ACPRemoteCloseCode.normal)
            throw ACPError.disconnected("Writing to the server failed.")
        }
    }

    public func close() async {
        finish(.closedLocally, code: ACPRemoteCloseCode.normal)
    }
}

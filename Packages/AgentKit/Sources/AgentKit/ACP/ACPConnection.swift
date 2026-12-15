import Foundation

/// What a connection does with the requests and notifications of the peer.
public protocol ACPMessageHandler: Sendable {
    /// Answers a request. Throw `ACPError.rpc` for an error the peer should see (an unknown method, bad
    /// parameters); any other error becomes a generic internal error without details.
    func handleRequest(method: String, params: JSONValue?) async throws -> JSONValue

    /// Handles a notification. Notifications arrive one by one, in the order they were sent.
    func handleNotification(method: String, params: JSONValue?) async
}

/// JSON-RPC 2.0 over an `ACPTransport`: requests with their responses, notifications, and the requests of the peer.
///
/// - Several requests may be in flight at once; a response finds its request by `id`.
/// - Everything that arrives is processed in order: a notification sent before a response is handled before the
///   request that waits for the response returns.
/// - The requests of the peer run concurrently (a permission request may wait for the user for minutes), but they
///   start in the order they arrived.
/// - Cancelling the task that waits for a request abandons it (a late response is dropped).
/// - When the transport ends or fails, every waiting request throws `ACPError.disconnected`.
public actor ACPConnection {
    private enum Inbound {
        case request(id: JSONValue, method: String, params: JSONValue?)
        case notification(method: String, params: JSONValue?)
        case response(id: Int, outcome: Result<JSONValue, ACPError>)
        case closed(ACPError)
    }

    private let transport: any ACPTransport
    private let diagnostic: (@Sendable (String) -> Void)?
    private var handler: (any ACPMessageHandler)?
    private var onClose: (@Sendable (ACPError) -> Void)?
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<JSONValue, any Error>] = [:]
    /// Run when the response to a request is taken from the inbound queue, before the next message is.
    private var responseHooks: [Int: @Sendable () async -> Void] = [:]
    private var outbox: AsyncStream<Data>.Continuation?
    private var inbox: AsyncStream<Inbound>.Continuation?
    private var readTask: Task<Void, Never>?
    private var writeTask: Task<Void, Never>?
    private var dispatchTask: Task<Void, Never>?
    private var running: [UUID: Task<Void, Never>] = [:]
    private var started = false
    private var closedReason: ACPError?
    private let maxPeerRequests: Int

    /// - Parameter maxPeerRequests: how many requests of the peer may run at once. An agent that sends more (a loop
    ///   that asks again and again without waiting for the answer) gets an error for the surplus at once, so it cannot
    ///   pile up tasks, cards and memory in the application.
    public init(
        transport: any ACPTransport, maxPeerRequests: Int = 64, diagnostic: (@Sendable (String) -> Void)? = nil
    ) {
        self.transport = transport
        self.maxPeerRequests = maxPeerRequests
        self.diagnostic = diagnostic
    }

    /// Why the connection ended, or `nil` while it is open.
    public var closeReason: ACPError? { closedReason }

    /// Starts reading. Call it once, before the first request.
    /// - Parameters:
    ///   - handler: answers the requests and notifications of the peer. It is released when the connection ends.
    ///   - onClose: called once, when the connection ends (also after `close()`).
    public func start(handler: any ACPMessageHandler, onClose: (@Sendable (ACPError) -> Void)? = nil) {
        guard !started, closedReason == nil else { return }
        started = true
        self.handler = handler
        self.onClose = onClose

        let (outStream, outContinuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .unbounded)
        outbox = outContinuation
        let (inStream, inContinuation) = AsyncStream<Inbound>.makeStream(bufferingPolicy: .unbounded)
        inbox = inContinuation

        let transport = transport
        writeTask = Task { [weak self] in
            for await message in outStream {
                do {
                    try await transport.send(message)
                } catch {
                    await self?.fail(.disconnected("The message could not be sent."))
                    return
                }
            }
        }
        readTask = Task { [weak self] in
            do {
                for try await line in transport.messages {
                    await self?.receive(line)
                }
                await self?.enqueueClosed(.disconnected("The agent closed the connection."))
            } catch let error as ACPError {
                await self?.enqueueClosed(error)
            } catch {
                await self?.enqueueClosed(.disconnected("Reading from the agent failed."))
            }
        }
        dispatchTask = Task { [weak self] in
            for await item in inStream {
                guard let self else { return }
                await self.dispatch(item)
            }
        }
    }

    /// Sends a request and waits for its response. Throws `ACPError.rpc` when the peer answers with an error,
    /// `ACPError.disconnected` when the connection ends, and `CancellationError` when the waiting task is cancelled.
    /// `onResponse` runs in the order of the inbound messages: when the response arrives, before any message the peer
    /// sent after it is handled (the caller itself resumes later).
    public func request(
        _ method: String, _ params: JSONValue? = nil, onResponse: (@Sendable () async -> Void)? = nil
    ) async throws -> JSONValue {
        if let closedReason { throw closedReason }
        let id = nextID
        nextID += 1
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "id": .int(id), "method": .string(method)]
        if let params { message["params"] = params }
        let data = Data(JSONValue.object(message).text.utf8)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue, any Error>) in
                if let closedReason {
                    continuation.resume(throwing: closedReason)
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    pending[id] = continuation
                    responseHooks[id] = onResponse
                    outbox?.yield(data)
                }
            }
        } onCancel: {
            Task { await self.abandon(id) }
        }
    }

    /// Sends a notification. Messages leave in the order of the calls.
    public func notify(_ method: String, _ params: JSONValue? = nil) throws {
        if let closedReason { throw closedReason }
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { message["params"] = params }
        outbox?.yield(Data(JSONValue.object(message).text.utf8))
    }

    /// Ends the connection and closes the transport.
    public func close() async {
        fail(.disconnected("The connection was closed."))
        await transport.close()
    }

    // MARK: - Receiving

    private func receive(_ line: Data) {
        guard let value = JSONValue.parse(line) else {
            diagnostic?("Received a message that is not JSON.")
            replyError(id: .null, code: ACPErrorCode.parseError, message: "Parse error")
            return
        }
        guard case .object(let object) = value else {
            diagnostic?("Received a JSON value that is not a message.")
            replyError(id: .null, code: ACPErrorCode.invalidRequest, message: "Invalid request")
            return
        }
        let id = object["id"]
        let validID: Bool
        switch id {
        case .some(.int), .some(.string): validID = true
        default: validID = false
        }
        guard object["jsonrpc"]?.stringValue == "2.0" else {
            diagnostic?("Received a message without \"jsonrpc\": \"2.0\".")
            if object["method"] != nil, validID, let id {
                replyError(id: id, code: ACPErrorCode.invalidRequest, message: "Invalid request")
            }
            return
        }
        if let method = object["method"] {
            guard let method = method.stringValue else {
                diagnostic?("Received a message whose method is not a string.")
                replyError(
                    id: validID ? (id ?? .null) : .null, code: ACPErrorCode.invalidRequest, message: "Invalid request")
                return
            }
            let params = object["params"]
            if let id {
                guard validID else {
                    replyError(id: .null, code: ACPErrorCode.invalidRequest, message: "Invalid request")
                    return
                }
                inbox?.yield(.request(id: id, method: method, params: params))
            } else {
                inbox?.yield(.notification(method: method, params: params))
            }
            return
        }
        // A response: `result` or `error`, and the `id` of a request of ours.
        guard case .some(.int(let responseID)) = id else {
            diagnostic?("Received a response with an unusable id.")
            return
        }
        if let error = object["error"] {
            guard let details = error.objectValue, let code = details["code"]?.intValue else {
                inbox?.yield(.response(id: responseID, outcome: .failure(.malformed("Error response without a code."))))
                return
            }
            let message = details["message"]?.stringValue ?? "Unknown error"
            inbox?.yield(
                .response(id: responseID, outcome: .failure(.rpc(code: code, message: message, data: details["data"]))))
        } else if let result = object["result"] {
            inbox?.yield(.response(id: responseID, outcome: .success(result)))
        } else {
            inbox?.yield(.response(id: responseID, outcome: .failure(.malformed("Response without result or error."))))
        }
    }

    private func enqueueClosed(_ reason: ACPError) {
        inbox?.yield(.closed(reason))
        inbox?.finish()
    }

    private func dispatch(_ item: Inbound) async {
        switch item {
        case .closed(let reason):
            fail(reason)
        case .response(let id, let outcome):
            guard let continuation = pending.removeValue(forKey: id) else {
                diagnostic?("Received a response to an unknown or abandoned request.")
                return
            }
            if let hook = responseHooks.removeValue(forKey: id) { await hook() }
            continuation.resume(with: outcome.mapError { $0 as any Error })
        case .notification(let method, let params):
            await handler?.handleNotification(method: method, params: params)
        case .request(let id, let method, let params):
            guard let handler else { return }
            guard running.count < maxPeerRequests else {
                diagnostic?("Refused a request of the agent: too many are running.")
                replyError(id: id, code: ACPErrorCode.internalError, message: "Too many requests are running")
                return
            }
            let key = UUID()
            running[key] = Task { [weak self] in
                let outcome: Result<JSONValue, ACPError>
                do {
                    outcome = .success(try await handler.handleRequest(method: method, params: params))
                } catch let error as ACPError {
                    if case .rpc = error {
                        outcome = .failure(error)
                    } else {
                        outcome = .failure(.rpc(code: ACPErrorCode.internalError, message: "Internal error"))
                    }
                } catch is CancellationError {
                    outcome = .failure(.rpc(code: ACPErrorCode.requestCancelled, message: "Request cancelled"))
                } catch {
                    outcome = .failure(.rpc(code: ACPErrorCode.internalError, message: "Internal error"))
                }
                await self?.finishRequest(key, id: id, outcome: outcome)
            }
        }
    }

    private func finishRequest(_ key: UUID, id: JSONValue, outcome: Result<JSONValue, ACPError>) {
        running[key] = nil
        switch outcome {
        case .success(let result):
            outbox?.yield(Data(JSONValue.object(["jsonrpc": "2.0", "id": id, "result": result]).text.utf8))
        case .failure(.rpc(let code, let message, let data)):
            replyError(id: id, code: code, message: message, data: data)
        case .failure:
            replyError(id: id, code: ACPErrorCode.internalError, message: "Internal error")
        }
    }

    private func replyError(id: JSONValue, code: Int, message: String, data: JSONValue? = nil) {
        var error: [String: JSONValue] = ["code": .int(code), "message": .string(message)]
        if let data { error["data"] = data }
        outbox?.yield(Data(JSONValue.object(["jsonrpc": "2.0", "id": id, "error": .object(error)]).text.utf8))
    }

    // MARK: - Ending

    private func abandon(_ id: Int) {
        responseHooks[id] = nil
        pending.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }

    private func fail(_ reason: ACPError) {
        guard closedReason == nil else { return }
        closedReason = reason
        let waiting = pending
        pending = [:]
        responseHooks = [:]
        for continuation in waiting.values { continuation.resume(throwing: reason) }
        for task in running.values { task.cancel() }
        running = [:]
        outbox?.finish()
        inbox?.finish()
        readTask?.cancel()
        dispatchTask?.cancel()
        handler = nil
        let callback = onClose
        onClose = nil
        callback?(reason)
        let transport = transport
        Task { await transport.close() }
    }
}

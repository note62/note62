import Foundation

/// The link to a remote agent: it opens the connection, keeps its state for the panel and, when the connection
/// drops, opens it again after a pause that doubles up to ``ACPRemoteOptions/backoffMax`` (with jitter, so that
/// the devices of one person do not come back at once).
///
/// One consumer (the conversation of the panel) calls ``open()`` and gets a transport for an ``ACPClient``. A
/// connection that dropped takes its ACP session with it: the agent on the server is not the same one after the
/// reconnect, so the consumer starts a new session (the panel hands the conversation over, as it does when the
/// agent is switched). While the connection is down the link keeps trying and the ``states`` say so.
///
/// - A refusal of the token (`401`, `403`, close code 4401 or 4403) is not tried again: the state is
///   ``ACPRemoteState/authenticationFailed(_:)`` until ``open()`` is called again (after the token was changed).
/// - Every other failure (no network, a refused upgrade, a missing hello, a lost connection) is tried again.
/// - A connection that ended because the application closed its transport leaves the link idle.
/// - The token is read for every try, handed to the header and not kept; nothing here puts it in a state, an error
///   or a log.
public actor ACPRemoteLink {
    /// The states in order; the first one is ``ACPRemoteState/idle``. A repeated state is not sent again.
    public nonisolated let states: AsyncStream<ACPRemoteState>
    public private(set) var state: ACPRemoteState = .idle

    private let endpoint: ACPRemoteEndpoint
    private let token: @Sendable () async throws -> String?
    private let connector: any ACPRemoteSocketConnector
    private let options: ACPRemoteOptions
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let random: @Sendable () -> Double
    private let now: @Sendable () -> Date
    private let sink: AsyncStream<ACPRemoteState>.Continuation
    private var runner: Task<Void, Never>?
    private typealias Waiter = CheckedContinuation<ACPRemoteTransport, any Error>
    private var waiters: [UUID: Waiter] = [:]
    private var order: [UUID] = []
    private var parked: ACPRemoteTransport?
    private var claimed: ACPRemoteTransport?
    private var closedForGood = false

    /// - Parameters:
    ///   - token: asked for before every try (it may have changed in the settings); `nil` means there is none.
    ///   - sleep: waits the given seconds and returns early when its task is cancelled.
    public init(
        endpoint: ACPRemoteEndpoint, token: @escaping @Sendable () async throws -> String?,
        connector: any ACPRemoteSocketConnector, options: ACPRemoteOptions = ACPRemoteOptions(),
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.endpoint = endpoint
        self.token = token
        self.connector = connector
        self.options = options
        self.sleep = sleep
        self.random = random
        self.now = now
        let (stream, sink) = AsyncStream<ACPRemoteState>.makeStream(bufferingPolicy: .unbounded)
        states = stream
        self.sink = sink
        sink.yield(.idle)
    }

    /// The pause before the `failures`th try in a row: doubling, at most `backoffMax`, shortened by up to half by
    /// jitter.
    func delay(afterFailures failures: Int) -> TimeInterval {
        let steps = min(max(failures, 1) - 1, 20)
        let full = min(options.backoffBase * Double(1 << steps), options.backoffMax)
        return full * (1 - 0.5 * min(max(random(), 0), 1))
    }

    /// Waits for an open connection and hands it over. Starts connecting when the link is idle. Throws
    /// ``ACPRemoteLinkError/authenticationFailed(_:)`` when the server refuses the token, ``ACPRemoteLinkError/ended``
    /// after ``close()``, and `CancellationError` when the calling task is cancelled (the link then stops trying
    /// when nobody else waits).
    public func open() async throws -> ACPRemoteTransport {
        if closedForGood { throw ACPRemoteLinkError.ended }
        if let ready = parked {
            parked = nil
            if ready.endReason == nil {
                claimed = ready
                return ready
            }
        }
        startRunnerIfNeeded()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: Waiter) in
                if closedForGood {
                    continuation.resume(throwing: ACPRemoteLinkError.ended)
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters[id] = continuation
                    order.append(id)
                }
            }
        } onCancel: {
            Task { await self.abandon(id) }
        }
    }

    /// Ends the link for good: the open connection is closed, the waiting `open()` calls throw and the states end
    /// with ``ACPRemoteState/ended``.
    public func close() async {
        guard !closedForGood else { return }
        closedForGood = true
        runner?.cancel()
        runner = nil
        failWaiters(ACPRemoteLinkError.ended)
        let open = [parked, claimed].compactMap { $0 }
        parked = nil
        claimed = nil
        setState(.ended)
        sink.finish()
        for transport in open { await transport.close() }
    }

    // MARK: - Running

    private func startRunnerIfNeeded() {
        guard runner == nil else { return }
        runner = Task { await self.run() }
    }

    private func setState(_ new: ACPRemoteState) {
        guard state != .ended, new != state else { return }
        state = new
        sink.yield(new)
    }

    private func abandon(_ id: UUID) {
        guard let continuation = waiters.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        continuation.resume(throwing: CancellationError())
        // Nobody waits and nobody has a connection: stop trying.
        if waiters.isEmpty, claimed == nil, parked == nil, runner != nil {
            runner?.cancel()
            runner = nil
            setState(.idle)
        }
    }

    private func failWaiters(_ error: any Error) {
        let all = waiters
        waiters = [:]
        order = []
        for continuation in all.values { continuation.resume(throwing: error) }
    }

    private func deliver(_ transport: ACPRemoteTransport) {
        guard let id = order.first, let continuation = waiters.removeValue(forKey: id) else {
            parked = transport
            return
        }
        order.removeFirst()
        claimed = transport
        continuation.resume(returning: transport)
    }

    private func authenticationFailed(_ reason: ACPRemoteAuthFailure) {
        runner = nil
        setState(.authenticationFailed(reason))
        failWaiters(ACPRemoteLinkError.authenticationFailed(reason))
    }

    private func run() async {
        var failures = 0
        while !Task.isCancelled {
            setState(.connecting(attempt: failures + 1))
            var failure = ACPRemoteFailure.unreachable
            do {
                let secret = try? await token()
                let transport = try await ACPRemoteDialer.dial(
                    endpoint: endpoint, token: secret, connector: connector, options: options, sleep: sleep)
                if Task.isCancelled || closedForGood {
                    await transport.close()
                    return
                }
                let since = now()
                setState(.connected)
                deliver(transport)
                switch await transport.waitUntilEnded() {
                case .closedLocally:
                    if !closedForGood {
                        runner = nil
                        claimed = nil
                        parked = nil
                        setState(.idle)
                    }
                    return
                case .authRevoked(let reason):
                    authenticationFailed(reason)
                    return
                case .failed(let reason):
                    failure = reason
                }
                if now().timeIntervalSince(since) >= options.stableAfter { failures = 0 }
                if claimed === transport { claimed = nil }
                if parked === transport { parked = nil }
            } catch is CancellationError {
                return
            } catch ACPRemoteLinkError.authenticationFailed(let reason) {
                authenticationFailed(reason)
                return
            } catch ACPRemoteLinkError.failed(let reason) {
                failure = reason
            } catch {
                failure = .unreachable
            }
            if Task.isCancelled { return }
            failures += 1
            let pause = delay(afterFailures: failures)
            setState(.reconnecting(attempt: failures, retryIn: pause, reason: failure))
            await sleep(pause)
        }
    }
}

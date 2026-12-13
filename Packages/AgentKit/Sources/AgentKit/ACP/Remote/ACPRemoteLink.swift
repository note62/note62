import Foundation

/// The link to a remote agent: it opens the connection when somebody asks for it (``open()``), keeps its state for
/// the panel and, while somebody waits, opens it again after a failure, after a pause that doubles up to
/// ``ACPRemoteOptions/backoffMax`` (with jitter, so that the devices of one person do not come back at once).
///
/// - Nothing connects by itself: with nobody waiting, a connection that dropped stays down (``ACPRemoteState/disconnected(_:)``)
///   and no agent process idles on the server for nobody. The next ``open()`` connects.
/// - One consumer (the conversation of the panel) calls ``open()`` and gets a transport for an ``ACPClient``. A
///   connection that dropped takes its ACP session with it: the consumer starts a new session (the panel hands the
///   conversation over, as it does when the agent is switched).
/// - A refusal of the token (`401`, `403`, close code 4401 or 4403) is not tried again: the state is
///   ``ACPRemoteState/authenticationFailed(_:)`` until ``open()`` is called again (after the token was changed).
/// - A failure that retrying cannot mend (another version of the protocol, a server that cannot enforce the
///   permission level or the excluded folders, `404`, `426`) is ``ACPRemoteState/failed(_:)`` and is not tried again.
///   Every other failure (no network, a refused upgrade, a missing hello, a lost connection) is tried again.
/// - A connection that ended because the application closed its transport leaves the link idle.
/// - The token is read for every try, handed to the header and not kept; nothing here puts it in a state, an error
///   or a log.
public actor ACPRemoteLink {
    /// The states in order; the first one is ``ACPRemoteState/idle``. A repeated state is not sent again.
    public nonisolated let states: AsyncStream<ACPRemoteState>
    public private(set) var state: ACPRemoteState = .idle

    private let endpoint: ACPRemoteEndpoint
    private let token: @Sendable () async throws -> String?
    private let policy: @Sendable () async -> ACPRemotePolicy
    private let connector: any ACPRemoteSocketConnector
    private let options: ACPRemoteOptions
    private let sleep: @Sendable (TimeInterval) async -> Void
    private let random: @Sendable () -> Double
    private let now: @Sendable () -> Date
    private let sink: AsyncStream<ACPRemoteState>.Continuation
    private var runner: Task<Void, Never>?
    /// Every runner has its own number; a runner that was replaced or abandoned changes nothing any more.
    private var generation = 0
    private typealias Waiter = CheckedContinuation<ACPRemoteTransport, any Error>
    private var waiters: [UUID: Waiter] = [:]
    private var order: [UUID] = []
    private var claimed: ACPRemoteTransport?
    private var closedForGood = false

    /// - Parameters:
    ///   - token: asked for before every try (it may have changed in the settings); `nil` means there is none.
    ///   - policy: the permission level and the excluded folders, asked for before every try (they may have changed).
    ///   - sleep: waits the given seconds and returns early when its task is cancelled.
    public init(
        endpoint: ACPRemoteEndpoint, token: @escaping @Sendable () async throws -> String?,
        policy: @escaping @Sendable () async -> ACPRemotePolicy = { ACPRemotePolicy() },
        connector: any ACPRemoteSocketConnector, options: ACPRemoteOptions = ACPRemoteOptions(),
        sleep: @escaping @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
        random: @escaping @Sendable () -> Double = { Double.random(in: 0..<1) },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.endpoint = endpoint
        self.token = token
        self.policy = policy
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
    /// when nobody else waits). A second `open()` waits until the transport handed out before it has ended (the link
    /// keeps one connection); the caller closes the transport when it is done with it.
    public func open() async throws -> ACPRemoteTransport {
        if closedForGood { throw ACPRemoteLinkError.ended }
        // A task that is cancelled already starts nothing: no runner would have an owner.
        try Task.checkCancellation()
        startRunnerIfNeeded()
        let id = UUID()
        let transport = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: Waiter) in
                if closedForGood {
                    continuation.resume(throwing: ACPRemoteLinkError.ended)
                } else if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                    stopRunnerIfNobodyWants()
                } else {
                    waiters[id] = continuation
                    order.append(id)
                }
            }
        } onCancel: {
            Task { await self.abandon(id) }
        }
        if Task.isCancelled {
            // The caller is gone and will not close it: no agent is left running on the server for nobody.
            if claimed === transport { claimed = nil }
            await transport.close()
            throw CancellationError()
        }
        return transport
    }

    /// Ends the link for good: the open connection is closed, the waiting `open()` calls throw and the states end
    /// with ``ACPRemoteState/ended``.
    public func close() async {
        guard !closedForGood else { return }
        closedForGood = true
        generation += 1
        runner?.cancel()
        runner = nil
        failWaiters(ACPRemoteLinkError.ended)
        let open = [claimed].compactMap { $0 }
        claimed = nil
        setState(.ended)
        sink.finish()
        for transport in open { await transport.close() }
    }

    /// How many `open()` calls wait (for the tests).
    var waiting: Int { waiters.count }

    // MARK: - Running

    private func startRunnerIfNeeded() {
        guard runner == nil else { return }
        generation += 1
        let mine = generation
        runner = Task { await self.run(mine) }
    }

    private func setState(_ new: ACPRemoteState) {
        guard state != .ended, new != state else { return }
        state = new
        sink.yield(new)
    }

    /// Nobody waits and nobody has a connection: stop trying.
    private func stopRunnerIfNobodyWants() {
        guard waiters.isEmpty, claimed == nil, runner != nil else { return }
        generation += 1
        runner?.cancel()
        runner = nil
        setState(.idle)
    }

    private func abandon(_ id: UUID) {
        guard let continuation = waiters.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }
        continuation.resume(throwing: CancellationError())
        stopRunnerIfNobodyWants()
    }

    private func failWaiters(_ error: any Error) {
        let all = waiters
        waiters = [:]
        order = []
        for continuation in all.values { continuation.resume(throwing: error) }
    }

    /// Hands the connection to the first one who waits. Returns false when nobody does (the waiters gave up).
    private func deliver(_ transport: ACPRemoteTransport) -> Bool {
        guard let id = order.first, let continuation = waiters.removeValue(forKey: id) else { return false }
        order.removeFirst()
        claimed = transport
        continuation.resume(returning: transport)
        return true
    }

    private func failed(_ reason: ACPRemoteFailure, _ mine: Int) {
        guard mine == generation else { return }
        runner = nil
        setState(.failed(reason))
        failWaiters(ACPRemoteLinkError.failed(reason))
    }

    private func authenticationFailed(_ reason: ACPRemoteAuthFailure, _ mine: Int) {
        guard mine == generation else { return }
        runner = nil
        setState(.authenticationFailed(reason))
        failWaiters(ACPRemoteLinkError.authenticationFailed(reason))
    }

    private enum AfterConnection {
        case stop
        case again
        case lost(ACPRemoteFailure)
    }

    /// Waits for the end of a connection and says what the loop does next.
    private func afterConnection(
        _ transport: ACPRemoteTransport, since: Date, failures: inout Int, _ mine: Int
    ) async -> AfterConnection {
        let end = await transport.waitUntilEnded()
        if claimed === transport { claimed = nil }
        guard mine == generation else { return .stop }
        let failure: ACPRemoteFailure
        switch end {
        case .closedLocally:
            // A new `open()` may have come before this task woke up: it is answered, not left waiting.
            if closedForGood { return .stop }
            if waiters.isEmpty {
                runner = nil
                setState(.idle)
                return .stop
            }
            failures = 0
            return .again
        case .authRevoked(let reason):
            authenticationFailed(reason, mine)
            return .stop
        case .failed(let reason):
            failure = reason
        }
        if now().timeIntervalSince(since) >= options.stableAfter { failures = 0 }
        if waiters.isEmpty {
            runner = nil
            setState(failure.isPermanent ? .failed(failure) : .disconnected(failure))
            return .stop
        }
        return .lost(failure)
    }

    private func run(_ mine: Int) async {
        var failures = 0
        while !Task.isCancelled {
            guard mine == generation else { return }
            setState(.connecting(attempt: failures + 1))
            var failure = ACPRemoteFailure.unreachable
            do {
                let secret = try? await token()
                let transport = try await ACPRemoteDialer.dial(
                    endpoint: endpoint, token: secret, policy: await policy(),
                    environment: .init(connector: connector, options: options, sleep: sleep))
                if Task.isCancelled || mine != generation || closedForGood || !deliver(transport) {
                    // Nobody wants it any more: no agent is left running on the server for nobody.
                    await transport.close()
                    if !closedForGood, mine == generation {
                        runner = nil
                        setState(.idle)
                    }
                    return
                }
                let since = now()
                setState(.connected)
                switch await afterConnection(transport, since: since, failures: &failures, mine) {
                case .stop: return
                case .again: continue
                case .lost(let reason): failure = reason
                }
            } catch is CancellationError {
                return
            } catch ACPRemoteLinkError.authenticationFailed(let reason) {
                if Task.isCancelled { return }
                authenticationFailed(reason, mine)
                return
            } catch ACPRemoteLinkError.failed(let reason) {
                failure = reason
            } catch {
                failure = .unreachable
            }
            if Task.isCancelled || mine != generation { return }
            if failure.isPermanent {
                failed(failure, mine)
                return
            }
            failures += 1
            let pause = delay(afterFailures: failures)
            setState(.reconnecting(attempt: failures, retryIn: pause, reason: failure))
            await sleep(pause)
        }
    }
}

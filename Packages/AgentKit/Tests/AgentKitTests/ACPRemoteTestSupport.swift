import Foundation
import Testing

@testable import AgentKit

let remoteToken = "tok-SECRET-0123456789"

/// A clock the test drives: `sleep` suspends until the test releases it (or the task is cancelled), so nothing waits
/// for real time and the order of the pauses is the order the test sees.
actor ManualSleeper {
    private struct Pending {
        let id: UUID
        let seconds: TimeInterval
        let continuation: CheckedContinuation<Void, Never>
    }

    private var pending: [Pending] = []
    private var watchers: [(seconds: TimeInterval, continuation: CheckedContinuation<Void, Never>)] = []
    private(set) var requested: [TimeInterval] = []

    nonisolated func sleeper() -> @Sendable (TimeInterval) async -> Void {
        { seconds in await self.sleep(seconds) }
    }

    func sleep(_ seconds: TimeInterval) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled {
                    continuation.resume()
                    return
                }
                pending.append(Pending(id: id, seconds: seconds, continuation: continuation))
                requested.append(seconds)
                let ready = watchers.filter { $0.seconds == seconds }
                watchers.removeAll { $0.seconds == seconds }
                for watcher in ready { watcher.continuation.resume() }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index).continuation.resume()
    }

    /// Returns when a sleep of this length is waiting.
    func waitForSleep(_ seconds: TimeInterval) async {
        if pending.contains(where: { $0.seconds == seconds }) { return }
        await withCheckedContinuation { watchers.append((seconds, $0)) }
    }

    /// Ends the oldest waiting sleep of this length.
    func release(_ seconds: TimeInterval) async {
        await waitForSleep(seconds)
        guard let index = pending.firstIndex(where: { $0.seconds == seconds }) else { return }
        pending.remove(at: index).continuation.resume()
    }

    func count(_ seconds: TimeInterval) -> Int { requested.filter { $0 == seconds }.count }
}

/// A WebSocket of the tests: the test (the "server") pushes what the client reads and sees what it sent.
final class FakeSocket: ACPRemoteSocket, @unchecked Sendable {
    private let frames: AsyncThrowingStream<ACPRemoteFrame, any Error>
    private let continuation: AsyncThrowingStream<ACPRemoteFrame, any Error>.Continuation
    private let lock = NSLock()
    private var iterator: AsyncThrowingStream<ACPRemoteFrame, any Error>.AsyncIterator
    private var sentTexts: [String] = []
    private var closeCodes: [Int] = []
    private var pings = 0
    private var onSend: (@Sendable (String) -> Void)?
    var pingFails = false

    init() {
        let (stream, continuation) = AsyncThrowingStream<ACPRemoteFrame, any Error>.makeStream()
        frames = stream
        self.continuation = continuation
        iterator = stream.makeAsyncIterator()
    }

    // The server side.
    func push(_ text: String) { continuation.yield(.text(text)) }
    func pushBinary(_ data: Data = Data([1, 2, 3])) { continuation.yield(.binary(data)) }
    func serverClose(code: Int?) { continuation.finish(throwing: ACPRemoteSocketError.closed(code: code)) }
    func serverDrop() { continuation.finish(throwing: ACPRemoteSocketError.failed) }
    func reject(status: Int) { continuation.finish(throwing: ACPRemoteSocketError.handshakeRejected(status: status)) }
    func hello(version: Int = 1, permissions: Bool = true, excludedFolders: Bool = true) {
        push(
            "{\"event\":\"hello\",\"protocol\":\(version),\"permissions\":\(permissions),"
                + "\"excludedFolders\":\(excludedFolders)}")
    }

    /// The `configure` message the client sent after the hello, as a value.
    var configuration: JSONValue? {
        sent.compactMap { JSONValue.parse(Data($0.utf8)) }.first { $0["event"]?.stringValue == "configure" }
    }
    func handleClientMessages(_ handler: @escaping @Sendable (String) -> Void) { lock.withLock { onSend = handler } }

    var sent: [String] { lock.withLock { sentTexts } }
    var closedWith: [Int] { lock.withLock { closeCodes } }
    var pingCount: Int { lock.withLock { pings } }

    // The client side.
    func receive() async throws -> ACPRemoteFrame {
        var local = lock.withLock { iterator }
        defer { lock.withLock { iterator = local } }
        guard let frame = try await local.next() else { throw ACPRemoteSocketError.failed }
        return frame
    }

    func send(_ text: String) async throws {
        let handler = lock.withLock { () -> (@Sendable (String) -> Void)? in
            sentTexts.append(text)
            return onSend
        }
        handler?(text)
    }

    func ping() async throws {
        let fails = lock.withLock { () -> Bool in
            pings += 1
            return pingFails
        }
        if fails { throw ACPRemoteSocketError.failed }
    }

    func close(code: Int) {
        lock.withLock { closeCodes.append(code) }
        continuation.finish(throwing: ACPRemoteSocketError.failed)
    }
}

/// Hands out the sockets the test prepared, one per connection, and remembers the requests.
final class FakeConnector: ACPRemoteSocketConnector, @unchecked Sendable {
    typealias Script = @Sendable (ACPRemoteRequest) async throws -> FakeSocket

    private let lock = NSLock()
    private var scripts: [Script] = []
    private var seen: [ACPRemoteRequest] = []
    private var limits: [Int] = []

    func enqueue(_ script: @escaping Script) { lock.withLock { scripts.append(script) } }

    /// The next connection gets this socket.
    func enqueue(_ socket: FakeSocket) { enqueue { _ in socket } }

    func enqueueFailure(_ error: any Error) { enqueue { _ in throw error } }

    var requests: [ACPRemoteRequest] { lock.withLock { seen } }
    var maxMessageBytes: [Int] { lock.withLock { limits } }

    func connect(_ request: ACPRemoteRequest, maxMessageBytes: Int) async throws -> any ACPRemoteSocket {
        let script = lock.withLock { () -> Script? in
            seen.append(request)
            limits.append(maxMessageBytes)
            return scripts.isEmpty ? nil : scripts.removeFirst()
        }
        guard let script else { throw ACPRemoteSocketError.failed }
        return try await script(request)
    }
}

/// Reads the states of a link one by one: the test waits for the state it expects, in order.
final class StateReader: @unchecked Sendable {
    private let lock = NSLock()
    private var iterator: AsyncStream<ACPRemoteState>.AsyncIterator
    private(set) var all: [ACPRemoteState] = []

    init(_ stream: AsyncStream<ACPRemoteState>) { iterator = stream.makeAsyncIterator() }

    func next() async -> ACPRemoteState? {
        var local = lock.withLock { iterator }
        let state = await local.next()
        lock.withLock {
            iterator = local
            if let state { all.append(state) }
        }
        return state
    }

    /// Skips states until `matches` is true; returns that state (`nil` when the stream ended first).
    @discardableResult
    func wait(_ matches: (ACPRemoteState) -> Bool) async -> ACPRemoteState? {
        while let state = await next() {
            if matches(state) { return state }
        }
        return nil
    }
}

/// A fake agent behind a socket: what the client sends goes to the agent over a pipe, what the agent says goes back
/// as text messages. The server said hello already.
struct RemoteAgentRig {
    let socket: FakeSocket
    let agent: FakeAgent

    static func make(
        protocolVersion: Int = 1, loadSession: Bool = false, other: @escaping FakeAgent.Handler = { _, _, _, _ in }
    ) async -> RemoteAgentRig {
        let socket = FakeSocket()
        let (bridge, agentSide) = makePipePair()
        let agent = FakeAgent(
            transport: agentSide,
            handler: scriptedAgent(protocolVersion: protocolVersion, loadSession: loadSession, other: other))
        await agent.start()
        let (queue, queueSink) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        socket.handleClientMessages { text in
            // The configure message is for the server, not for the agent.
            if JSONValue.parse(Data(text.utf8))?["event"]?.stringValue == "configure" { return }
            queueSink.yield(text)
        }
        Task {
            for await text in queue { try? await bridge.send(Data(text.utf8)) }
        }
        Task {
            do { for try await line in bridge.messages { socket.push(utf8(line)) } } catch {}
        }
        socket.hello()
        return RemoteAgentRig(socket: socket, agent: agent)
    }
}

let remoteAddress = "wss://agents.example.com/v/main/.note62d/acp"

func makeEndpoint(_ address: String = remoteAddress, agent: String? = nil) throws -> ACPRemoteEndpoint {
    try ACPRemoteEndpoint(address: address, agentID: agent)
}

/// A link over a fake connector and a manual clock.
struct LinkRig {
    let link: ACPRemoteLink
    let connector: FakeConnector
    let sleeper: ManualSleeper
    let states: StateReader

    static func make(
        token: String? = remoteToken, options: ACPRemoteOptions = LinkRig.defaultOptions, agent: String? = nil,
        policy: ACPRemotePolicy = ACPRemotePolicy(),
        now: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 0) }
    ) throws -> LinkRig {
        let connector = FakeConnector()
        let sleeper = ManualSleeper()
        let link = ACPRemoteLink(
            endpoint: try makeEndpoint(agent: agent), token: { token }, policy: { policy }, connector: connector,
            options: options,
            sleep: sleeper.sleeper(), random: { 0 }, now: now)
        return LinkRig(link: link, connector: connector, sleeper: sleeper, states: StateReader(link.states))
    }

    /// Odd pauses, so that the sleeps of the greeting, the ping and the backoff are told apart.
    static var defaultOptions: ACPRemoteOptions {
        var options = ACPRemoteOptions()
        options.helloTimeout = 7
        options.pingInterval = 31
        options.backoffBase = 1
        options.backoffMax = 8
        options.stableAfter = 100
        return options
    }
}

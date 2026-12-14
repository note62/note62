import AgentKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

let panelRemoteAddress = "wss://agents.example.com/v/main/.note62d/acp"
let panelRemoteToken = "tok-SECRET-0123456789"

/// The server side of a WebSocket in the tests of the panel: it says hello, takes the `configure` message and passes
/// everything else to a scripted agent (the way `note62d` passes it to the stdio of an agent). Nothing touches the
/// network.
final class PanelServerSocket: ACPRemoteSocket, @unchecked Sendable {
    private let frames: AsyncThrowingStream<ACPRemoteFrame, any Error>
    private let continuation: AsyncThrowingStream<ACPRemoteFrame, any Error>.Continuation
    private let lock = NSLock()
    private var iterator: AsyncThrowingStream<ACPRemoteFrame, any Error>.AsyncIterator
    private var sentTexts: [String] = []
    private var closeCodes: [Int] = []
    private var relay: (@Sendable (String) -> Void)?
    /// The agent lives as long as its server socket (it stops answering when nothing holds it).
    private var served: ScriptedACPAgent?

    init() {
        let (stream, continuation) = AsyncThrowingStream<ACPRemoteFrame, any Error>.makeStream()
        frames = stream
        self.continuation = continuation
        iterator = stream.makeAsyncIterator()
    }

    // The server.
    func push(_ text: String) { continuation.yield(.text(text)) }
    func hello(permissions: Bool = true, excludedFolders: Bool = true) {
        push(
            "{\"event\":\"hello\",\"protocol\":1,\"permissions\":\(permissions),\"excludedFolders\":\(excludedFolders)}"
        )
    }
    func serverClose(code: Int?) { continuation.finish(throwing: ACPRemoteSocketError.closed(code: code)) }
    func serverDrop() { continuation.finish(throwing: ACPRemoteSocketError.failed) }
    func reject(status: Int) { continuation.finish(throwing: ACPRemoteSocketError.handshakeRejected(status: status)) }

    /// What the client sent to the server (`configure` and the messages of ACP).
    var sent: [String] { lock.withLock { sentTexts } }
    var closedWith: [Int] { lock.withLock { closeCodes } }

    /// The `configure` message of the client.
    var configuration: JSONValue? {
        sent.compactMap { JSONValue.parse(Data($0.utf8)) }.first { $0["event"]?.stringValue == "configure" }
    }

    /// Hands the messages of ACP to the agent and what it says back to the client.
    func serve(_ agent: ScriptedACPAgent) {
        let transport = agent.transport
        let (queue, sink) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        lock.withLock {
            served = agent
            relay = { text in
                if JSONValue.parse(Data(text.utf8))?["event"]?.stringValue == "configure" { return }
                sink.yield(text)
            }
        }
        Task { for await text in queue { try? await transport.send(Data(text.utf8)) } }
        Task {
            do {
                for try await line in transport.messages {
                    if let text = String(bytes: line, encoding: .utf8) { push(text) }
                }
            } catch {}
        }
    }

    // The client.
    func receive() async throws -> ACPRemoteFrame {
        var local = lock.withLock { iterator }
        defer { lock.withLock { iterator = local } }
        guard let frame = try await local.next() else { throw ACPRemoteSocketError.failed }
        return frame
    }

    func send(_ text: String) async throws {
        let handler = lock.withLock { () -> (@Sendable (String) -> Void)? in
            sentTexts.append(text)
            return relay
        }
        handler?(text)
    }

    func ping() async throws {}

    func close(code: Int) {
        lock.withLock { closeCodes.append(code) }
        continuation.finish(throwing: ACPRemoteSocketError.failed)
    }
}

/// Hands out the sockets the test prepared, one for each connection, and remembers the requests.
final class PanelConnector: ACPRemoteSocketConnector, @unchecked Sendable {
    typealias Script = @Sendable () async throws -> PanelServerSocket

    private let lock = NSLock()
    private var scripts: [Script] = []
    private var seen: [ACPRemoteRequest] = []

    var requests: [ACPRemoteRequest] { lock.withLock { seen } }

    /// Runs on the first connection, after the rules were read for it (a change of the settings while the agent starts).
    func onFirstConnect(_ action: @escaping @Sendable () async -> Void) { lock.withLock { firstConnect = action } }
    private var firstConnect: (@Sendable () async -> Void)?

    /// The next connection reaches a server that runs this agent.
    @discardableResult
    func serve(_ agent: ScriptedACPAgent, permissions: Bool = true, excludedFolders: Bool = true) -> PanelServerSocket {
        let socket = PanelServerSocket()
        socket.serve(agent)
        socket.hello(permissions: permissions, excludedFolders: excludedFolders)
        lock.withLock { scripts.append { socket } }
        return socket
    }

    /// The next connection is answered like this (a refusal of the upgrade, a close with a code).
    func answer(_ prepare: @escaping @Sendable (PanelServerSocket) -> Void) {
        let socket = PanelServerSocket()
        prepare(socket)
        lock.withLock { scripts.append { socket } }
    }

    func failToConnect() { lock.withLock { scripts.append { throw ACPRemoteSocketError.failed } } }

    func connect(_ request: ACPRemoteRequest, maxMessageBytes: Int) async throws -> any ACPRemoteSocket {
        let script = lock.withLock { () -> Script? in
            seen.append(request)
            return scripts.isEmpty ? nil : scripts.removeFirst()
        }
        guard let script else { throw ACPRemoteSocketError.failed }
        if let action = lock.withLock({ () -> (@Sendable () async -> Void)? in
            defer { firstConnect = nil }
            return firstConnect
        }) {
            await action()
        }
        return try await script()
    }
}

/// Pauses that last until the test lets them go (or the task is cancelled): no real time passes.
actor PanelSleeper {
    private struct Pending {
        let id: UUID
        let seconds: TimeInterval
        let continuation: CheckedContinuation<Void, Never>
    }

    private var pending: [Pending] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    nonisolated func sleeper() -> @Sendable (TimeInterval) async -> Void { { await self.sleep($0) } }

    func sleep(_ seconds: TimeInterval) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled {
                    continuation.resume()
                    return
                }
                pending.append(Pending(id: id, seconds: seconds, continuation: continuation))
                let waiting = watchers
                watchers = []
                for watcher in waiting { watcher.resume() }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index).continuation.resume()
    }

    /// Ends the oldest pause of at most `limit` seconds (the pauses between two tries; the greeting and the ping are
    /// longer in the options of these tests), and waits for one to begin.
    func releaseTryPause(upTo limit: TimeInterval = 3) async {
        while true {
            if let index = pending.firstIndex(where: { $0.seconds <= limit }) {
                pending.remove(at: index).continuation.resume()
                return
            }
            await withCheckedContinuation { watchers.append($0) }
        }
    }
}

/// The panel with a remote agent of the settings, a scripted server and the vault of a temporary folder.
@MainActor
struct RemoteSetup {
    let folder: TempFolder
    let session: VaultSession
    let settings: AgentSettingsModel
    let panel: AgentPanelModel
    let connector: PanelConnector
    let sleeper: PanelSleeper
    let agentID: String
    let history: URL

    static func make(
        token: String? = panelRemoteToken, sandboxed: Bool = false,
        mcpServers: @escaping @MainActor (ACPAgentCapabilities) -> [ACPMCPServer] = { _ in [] }
    ) async throws -> RemoteSetup {
        let folder = try TempFolder()
        try folder.write("Garden.md", "# Garden\n\n- [ ] Water the plants\n")
        try folder.write("Secret/Plan.md", "# Plan\n")
        let session = try await makeIndexedSession(folder)
        let settings = AgentSettingsModel(store: MemoryAgentSettingsStore(), secrets: InMemorySecretStore())
        let connector = PanelConnector()
        let sleeper = PanelSleeper()
        var options = ACPRemoteOptions()
        // Odd pauses: the greeting and the ping are told from the pause between two tries, and none of them is
        // real time (the sleeper never lets a pause go by itself).
        options.helloTimeout = 7
        options.pingInterval = 31
        options.backoffBase = 1
        options.backoffMax = 3
        settings.remoteEnvironment = RemoteLinkEnvironment(
            connector: connector, options: options, sleep: sleeper.sleeper())
        let id = try await settings.addRemoteAgent(name: "Server Agent", address: panelRemoteAddress, agentID: "claude")
        if let token { await settings.saveRemoteToken(token, agent: id) }
        // With a history, the conversation is a record that keeps the ID of the session (`session/load` needs it).
        let history = folder.url.deletingLastPathComponent().appendingPathComponent("history-" + UUID().uuidString)
        let panel = AgentPanelModel(
            session: session, settings: settings, isSandboxed: sandboxed, mcpServers: mcpServers,
            historyDirectory: history)
        return RemoteSetup(
            folder: folder, session: session, settings: settings, panel: panel, connector: connector,
            sleeper: sleeper, agentID: id, history: history)
    }

    func finish() {
        panel.shutdown()
        session.stop()
        try? FileManager.default.removeItem(at: history)
        withExtendedLifetime(folder) {}
    }

    /// Sends a message and waits for the turn to end.
    func ask(_ text: String) async -> Bool {
        panel.draft = text
        panel.send()
        return await eventually { !panel.isRunning }
    }

    var failures: [AgentFailure] {
        panel.entries.compactMap { if case .failure(let failure) = $0.kind { failure } else { nil } }
    }

    var answers: [String] {
        panel.entries.compactMap { if case .assistant(let text) = $0.kind { text } else { nil } }
    }

    var changedPaths: [[String]] {
        panel.entries.compactMap { if case .externalChanges(let paths, _) = $0.kind { paths } else { nil } }
    }
}

/// The text blocks of the prompts a scripted agent got.
func promptTexts(_ agent: ScriptedACPAgent) -> [String] {
    agent.messages.filter { $0["method"]?.stringValue == "session/prompt" }.flatMap {
        ($0["params"]?["prompt"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }
    }
}

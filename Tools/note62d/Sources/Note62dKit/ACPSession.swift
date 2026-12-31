import Foundation
import HummingbirdWebSocket
import MCPKit
import NIOCore
import SyncKit

/// Close codes of the protocol (docs/08, "Vzdálení agenti").
enum ACPCloseCode {
    static let normal: UInt16 = 1000
    static let goingAway: UInt16 = 1001
    static let policy: UInt16 = 1008
    static let tooLarge: UInt16 = 1009
    static let unauthorized: UInt16 = 4401
    static let forbidden: UInt16 = 4403
    static let tooManyConnections: UInt16 = 4429
    static let agentFailed: UInt16 = 4500
}

/// Closes the connection with a code of the protocol.
func closeSocket(_ outbound: WebSocketOutboundWriter, _ code: UInt16, _ reason: String) async {
    let text = String(reason.prefix(100))
    switch code {
    case ACPCloseCode.normal: try? await outbound.close(.normalClosure, reason: text)
    case ACPCloseCode.goingAway: try? await outbound.close(.goingAway, reason: text)
    case ACPCloseCode.policy: try? await outbound.close(.policyViolation, reason: text)
    case ACPCloseCode.tooLarge: try? await outbound.close(.messageTooLarge, reason: text)
    default: try? await outbound.close(.unknown(code), reason: text)
    }
}

/// What the check before the upgrade decided: a connection that is accepted only to be closed with a code (a client
/// that was refused by an HTTP status of the WebSocket library would only see a redirect), or a session.
enum ACPAdmission: Sendable {
    case refuse(code: UInt16, reason: String)
    /// The client does not fit the encryption of the vault: told so in a way it can show, then closed.
    case incompatible
    case session(ACPSessionRequest)
}

struct ACPSessionRequest: Sendable {
    let host: ACPHost
    let service: VaultService
    let token: AccessToken
    let agent: ACPAgentConfiguration
    /// The address the server listens on (`[server] host`).
    let listeningHost: String
    /// Whether the messages are sealed, decided by the vault of this server alone.
    let security: AgentChannelSecurity
    let reservations: [ConnectionLimiter.Reservation]
    var recheckInterval: Duration = .seconds(5)
}

/// One connection of a remote agent (docs/13): the hello, the `configure` of the client, the working copy and the agent
/// process, the messages in both directions, and the end of it all (the agent ended, the changes applied, the copy
/// removed) whichever way the connection ends.
struct ACPSession: Sendable {
    let request: ACPSessionRequest
    private var host: ACPHost { request.host }
    private var configuration: ACPConfiguration { host.configuration }

    /// What the server says first. It promises nothing about restricting the agent: the agent runs with full rights
    /// (docs/08, "Plná práva"), and the working copy is a view of the files, not a boundary.
    static let hello = #"{"event":"hello","protocol":1}"#
    /// The hello of a server that gives its agent the Note62 tools.
    static let helloWithTools = #"{"event":"hello","protocol":1,"tools":true}"#

    private enum Ending {
        case clientGone, agentEnded, revoked, violation(String), tooLarge

        var isClientGone: Bool {
            if case .clientGone = self { return true }
            return false
        }
    }

    /// What has to be undone at the end.
    private final class Resources: @unchecked Sendable {
        var copy: ACPWorkingCopy?
        var process: AgentProcess?
        var processID: UUID?
        var writeBack: ACPWriteBack?
        var tools: ACPToolSession?
        private let lock = NSLock()
        private var discarding = false

        /// The token was revoked or changed: what the agent did since is not applied, ever (not after a turn, not at
        /// the end), whatever the client does afterwards.
        var discardChanges: Bool {
            get { lock.withLock { discarding } }
            set { lock.withLock { discarding = newValue } }
        }
    }

    func run(_ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter) async throws {
        guard await host.activate(request.reservations) else {
            try? await Task.sleep(for: .milliseconds(50))  // a workaround, see `serveAgent`
            await closeSocket(outbound, ACPCloseCode.tooManyConnections, "too many connections")
            await host.release(request.reservations)
            return
        }
        host.sessionBegan()
        let resources = Resources()
        host.resourcesObserver?(resources)
        var failure: (any Error)?
        do {
            try await converse(inbound, outbound, resources)
        } catch {
            failure = error
        }
        await finish(resources)
        // An error of the connection itself (a message that is too large) is closed by the WebSocket library.
        if let failure { throw failure }
    }

    // MARK: The conversation

    private func converse(
        _ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter, _ resources: Resources
    ) async throws {
        // A sealed frame is a little longer than its message.
        let maxFrame = ACPConfiguration.maxMessageBytes + AgentChannel.overhead
        var iterator = inbound.messages(maxSize: maxFrame).makeAsyncIterator()
        guard let (wire, configure) = try await open(&iterator, outbound) else { return }
        // What the token allows; the client does not ask for a level.
        let permission = Self.effective(token: request.token)
        guard let relay = await start(configure, permission, outbound, resources), let process = resources.process
        else { return }
        let interval = request.recheckInterval
        let ending = await withTaskGroup(of: Ending.self) { group in
            group.addTask {
                await pumpAgent(
                    process, relay, outbound, resources,
                    PumpRules(wire: wire, writes: permission == .write, tellsConflicts: configure.wantsConflictEvents))
            }
            group.addTask { await watchToken(every: interval, outbound, resources, process) }
            let mine = await pumpClient(&iterator, relay, wire, process)
            group.cancelAll()
            // The client side is over; when the agent ended or the token went first, that is the reason.
            var other: Ending = .clientGone
            for await ending in group where !ending.isClientGone { other = ending }
            return mine.isClientGone ? other : mine
        }
        if case .violation(let reason) = ending {
            await closeSocket(outbound, ACPCloseCode.policy, wire.reason(reason))
        } else if case .tooLarge = ending {
            await closeSocket(outbound, ACPCloseCode.tooLarge, "message too large")
        }
    }

    /// Looks every `interval` whether the token is still valid (an owner revokes it by removing it from the token
    /// store); when it is not, closes the connection with 4401.
    private func watchToken(
        every interval: Duration, _ outbound: WebSocketOutboundWriter, _ resources: Resources, _ process: AgentProcess
    ) async -> Ending {
        while !Task.isCancelled {
            try? await Task.sleep(for: interval)
            if Task.isCancelled { break }
            if !tokenIsValid() {
                // Decided here, not by whatever the client does next: from now on nothing is applied, and the agent is
                // ended (which also frees a write to an agent that does not read).
                resources.discardChanges = true
                process.closeInput()
                await closeSocket(outbound, ACPCloseCode.unauthorized, "the token is no longer valid")
                await process.terminate(grace: configuration.terminateGrace)
                return .revoked
            }
        }
        return .clientGone
    }

    /// The same token with the same rights: a token that was changed to read-only does not go on writing.
    private func tokenIsValid() -> Bool {
        let token = request.token
        let service = request.service
        return service.registry.tokens(vault: service.name, scope: .acp).contains {
            $0.name == token.name && $0.secret == token.secret && $0.permission == token.permission
                && $0.writeMode == token.writeMode
        }
    }

    /// The start of a connection: the greetings of an encrypted one, the hello, and the first message of the client,
    /// which must be `configure`, within the time the configuration allows. Nothing is started before it: on an
    /// encrypted connection it is also the proof that the client has the vault key.
    private func open(
        _ iterator: inout WebSocketInboundMessageStream.AsyncIterator, _ outbound: WebSocketOutboundWriter
    ) async throws -> (ACPWire, ACPConfigure)? {
        let timeout = configuration.configureTimeout
        let isPlain = if case .plain = request.security { true } else { false }
        let expected = isPlain ? "configure expected" : ""
        let watchdog = Task {
            try await Task.sleep(for: .seconds(timeout))
            await closeSocket(outbound, ACPCloseCode.policy, expected)
        }
        defer { watchdog.cancel() }
        do {
            guard let wire = try await ACPWire.handshake(request.security, &iterator, outbound) else { return nil }
            try await wire.send(configuration.tools ? Self.helloWithTools : Self.hello, outbound)
            guard let message = try await iterator.next() else { return nil }
            guard case .text(let text) = try wire.receive(message), let configure = ACPConfigure(text) else {
                await closeSocket(outbound, ACPCloseCode.policy, expected)
                return nil
            }
            return (wire, configure)
        } catch is AgentChannelError {
            await closeSocket(outbound, ACPCloseCode.policy, "")
            return nil
        }
    }

    /// Whether the changes of the agent reach the vault: only with a token that may write directly (the access of the
    /// client to the server, not a restriction of the agent).
    static func effective(token: AccessToken) -> ACPConfigure.Level {
        token.permission == .write && token.writeMode == .direct ? .write : .read
    }

    // MARK: Starting

    /// Makes the working copy and starts the agent; nil (after the close with 4500) when either does not work.
    private func start(
        _ configure: ACPConfigure, _ permission: ACPConfigure.Level, _ outbound: WebSocketOutboundWriter,
        _ resources: Resources
    ) async -> ACPRelay? {
        let service = request.service
        let agent = request.agent
        let limits = configuration
        let work = host.workDirectory
        let excluded = service.excludedFolders
        let copy: ACPWorkingCopy
        do {
            let vault = service.vault
            copy = try await blockingThrowing {
                let policy = try ACPViewPolicy(
                    vault: vault, serverExclusions: excluded)
                return try ACPWorkingCopy(policy: policy, limits: limits, workDirectory: work)
            }
        } catch {
            host.log("agent session refused: the working copy could not be made: \(error)")
            await closeSocket(outbound, ACPCloseCode.agentFailed, "the vault could not be prepared")
            return nil
        }
        resources.copy = copy
        let workspace = copy.workspace.path
        let environment = ACPEnvironment.build(
            for: agent, server: host.environment, temporary: copy.temporary.path, workingDirectory: workspace)
        let arguments = agent.arguments.map { $0.replacingOccurrences(of: "{cwd}", with: workspace) }
        let log = host.log
        let name = agent.name
        let errors = ErrorLines()
        do {
            let process = try AgentProcess(
                command: agent.command, arguments: arguments, workingDirectory: workspace, environment: environment,
                maxLineBytes: ACPConfiguration.maxMessageBytes,
                onError: { line in
                    if let text = errors.next(line) { log("agent \(name): \(text)") }
                })
            resources.process = process
            resources.processID = host.register(process)
        } catch {
            host.log("agent session refused: \(error)")
            await closeSocket(outbound, ACPCloseCode.agentFailed, "the agent could not be started")
            return nil
        }
        if permission == .write {
            var writeBack = ACPWriteBack(
                service: service, tokenName: request.token.name, agentName: agent.name, limits: limits, log: log)
            // Asked before every change and inside its commit: a revocation stops a batch that is already running.
            // `resources` is held weakly: the closure belongs to what `resources` owns, and must not keep it alive.
            writeBack.authorized = { [weak resources, session = self] in
                guard let resources, !resources.discardChanges else { return false }
                return session.tokenIsValid()
            }
            writeBack.language = configure.language
            resources.writeBack = writeBack
        }
        host.log(
            "agent session started: vault \(service.name), agent \(agent.name), token \(request.token.name), "
                + "changes reach the vault: \(permission == .write)"
        )
        return ACPRelay(workspace: workspace, servers: openTools(resources))
    }

    /// Opens the tools for this session and returns the entry of `mcpServers` that reaches them. An agent without
    /// them still works with its files, so a failure is only logged.
    private func openTools(_ resources: Resources) -> [JSONValue] {
        guard configuration.tools, let port = host.listeningPort else { return [] }
        let service = request.service
        // Write tools only where the changes of the agent reach the vault at all.
        let changes = resources.copy.flatMap { copy in
            resources.writeBack.map {
                ACPToolChanges(copy: copy, maxFileBytes: configuration.maxFileBytes, authorized: $0.authorized)
            }
        }
        do {
            let session = ACPToolSession(
                vault: service.name, client: request.token.name, permission: changes == nil ? .read : .write,
                endpoint: try service.agentTools(changes: changes, log: host.log))
            host.toolSessions.add(session)
            resources.tools = session
            let address = ACPToolServer.address(host: request.listeningHost, port: port, vault: service.name)
            return [ACPToolServer.entry(command: host.bridgeCommand, address: address, token: session.token.secret)]
        } catch {
            host.log("agent session without the Note62 tools: \(error)")
            return []
        }
    }

    /// Lines of the error output of an agent that go into the log: the first ones, cleaned and cut.
    private final class ErrorLines: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func next(_ line: String) -> String? {
            let number = lock.withLock { () -> Int in
                count += 1
                return count
            }
            if number <= 200 { return WriteAuditEntry.clean(line) }
            return number == 201 ? "further output on the error stream is not logged" : nil
        }
    }

    // MARK: The two directions

    private func pumpClient(
        _ iterator: inout WebSocketInboundMessageStream.AsyncIterator, _ relay: ACPRelay, _ wire: ACPWire,
        _ process: AgentProcess
    ) async -> Ending {
        var binaries = 0
        do {
            while let message = try await iterator.next() {
                guard case .text(let text) = try wire.receive(message) else {
                    binaries += 1
                    if binaries > 100 { return .violation("binary frames") }
                    continue
                }
                if text.utf8.count > ACPConfiguration.maxMessageBytes { return .tooLarge }
                switch relay.toAgent(text) {
                case .reject(let reason): return .violation(reason)
                case .forward(let line):
                    do { try await process.send(line) } catch { return .agentEnded }
                }
            }
        } catch is AgentChannelError {
            return .violation("")
        } catch {
            if Task.isCancelled { return .clientGone }
            // The library throws this when the message is longer than the limit; any other failure is a broken stream.
            return String(describing: error).contains("messageTooLarge") ? .tooLarge : .violation("protocol error")
        }
        return .clientGone
    }

    /// What the pump of the agent's messages does besides passing them on.
    private struct PumpRules {
        /// How the messages go to the client.
        var wire: ACPWire
        /// The changes of a turn are applied to the vault.
        var writes: Bool
        /// The client asked for the `conflict` events.
        var tellsConflicts: Bool
    }

    private func pumpAgent(
        _ process: AgentProcess, _ relay: ACPRelay, _ outbound: WebSocketOutboundWriter, _ resources: Resources,
        _ rules: PumpRules
    ) async -> Ending {
        for await line in process.lines {
            process.consumed(line)
            // Whatever is not a JSON object (a stray line of output) is not a message.
            guard line.first(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) == UInt8(ascii: "{") else { continue }
            // The changes of a turn are applied before the client is told the turn is over.
            if relay.endsTurn(line), rules.writes, !resources.discardChanges, let copy = resources.copy {
                if let writeBack = resources.writeBack {
                    let report = await writeBack.apply(copy, final: false)
                    if report.changedAnything { host.log(Self.summary(report, final: false)) }
                    // The client hears of a conflict before it hears that the turn is over.
                    if rules.tellsConflicts {
                        do {
                            for notice in report.conflictNotices.prefix(ACPConfiguration.maxConflictEvents) {
                                try await rules.wire.send(notice.event, outbound)
                            }
                        } catch {
                            process.closeInput()
                            return .clientGone
                        }
                    }
                }
            }
            // A line that is not valid UTF-8 is not a message of the protocol either.
            guard let text = String(data: line, encoding: .utf8) else { continue }
            do {
                try await rules.wire.send(text, outbound)
            } catch {
                process.closeInput()  // a write to an agent that does not read must not hold the session
                return .clientGone
            }
        }
        if Task.isCancelled { return .clientGone }
        if process.overflowed {
            await closeSocket(outbound, ACPCloseCode.agentFailed, "the agent wrote a message that is too large")
            return .violation("the agent wrote a message that is too large")
        }
        // The agent closed its output: it is over. It is ended for certain, and the client told how it went.
        await process.terminate(grace: configuration.terminateGrace)
        let status = await process.waitForExit()
        if status == 0 {
            await closeSocket(outbound, ACPCloseCode.normal, "the agent ended")
        } else {
            await closeSocket(outbound, ACPCloseCode.agentFailed, "the agent ended with an error")
        }
        return .agentEnded
    }

    // MARK: The end

    /// Ends the agent, applies what is left, removes the copy and gives the places back. Not cancelled when the
    /// connection is (the server stops): the changes of the agent are not lost to it.
    private func finish(_ resources: Resources) async {
        await Task {
            if let process = resources.process {
                await process.terminate(grace: configuration.terminateGrace)
                if let id = resources.processID { host.unregister(id) }
            }
            if let copy = resources.copy {
                if !tokenIsValid() { resources.discardChanges = true }
                if resources.discardChanges {
                    host.log("agent changes not applied: the token was revoked or changed")
                } else if let writeBack = resources.writeBack {
                    let report = await writeBack.apply(copy, final: true)
                    host.log(Self.summary(report, final: true))
                }
                let removed = await blockingWork { copy.remove() }
                if !removed {
                    host.log("the working copy of a session could not be removed, it is left for the next start")
                }
            }
            // The token of the tools stops with the session.
            if let tools = resources.tools { host.toolSessions.remove(tools) }
            // Nothing of the session stays reachable from what outlives it.
            resources.writeBack = nil
            resources.copy = nil
            resources.process = nil
            await host.release(request.reservations)
            host.sessionEnded()
        }.value
    }

    /// A line for the log: only counts, never paths or text.
    static func summary(_ report: ACPSyncReport, final: Bool) -> String {
        var parts = [
            "\(report.written) written", "\(report.deleted) deleted", "\(report.conflicts) conflicts",
            "\(report.refused) refused", "\(report.failed) failed",
        ]
        if report.ignored > 0 { parts.append("\(report.ignored) not notes") }
        if report.deferred > 0 { parts.append("\(report.deferred) left for later") }
        return "agent changes applied" + (final ? " at the end: " : ": ") + parts.joined(separator: ", ")
    }
}

/// Blocking work that can fail, off the cooperative pool.
func blockingThrowing<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async { continuation.resume(with: Result { try work() }) }
    }
}

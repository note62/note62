import AgentKit
import Foundation
import VaultKit

// The conversation of the panel with a remote ACP agent (docs/08, "Vzdálení agenti"): choosing it, connecting, what
// happens when the connection drops, and what the agent changed on the server. `ACPClient` and `ACPRemoteLink` of
// AgentKit do the protocol and the connection; the rest of the conversation is the one of every ACP agent
// (`AgentPanelModel+ACP`).

/// What the panel keeps about the remote agent of the conversation.
@MainActor
final class RemotePanelState {
    /// What the panel shows of the connection (it follows the states of `link`).
    let connection = RemoteAgentConnection()
    /// The link of the conversation (a new one for every connection that is made on a message).
    var link: ACPRemoteLink?
    /// What the link last connected to (the agent and the rules the server was given).
    var target: RemoteTarget?
    /// Whether the server's copy of the vault is the vault (docs/08, "Čerstvost kopie").
    var freshness = RemoteVaultFreshness()
    var tracker = RemoteChangeTracker()
    /// Listens to the synchronization runs of the vault.
    var feedTask: Task<Void, Never>?
    /// How many reports the feed had published when the panel began to listen, and how many the panel has handled
    /// since (`AgentPanelModel.waitForHandledRuns`).
    var feedBaseline = 0
    var feedHandled = 0
    /// How many reports the feed has published so far; `nil` when the feed cannot tell (then the wait is one hop).
    var feedPublished: (@MainActor () -> Int)?
    /// Listens to the conflicts the server reports on the open connection.
    var conflictTask: Task<Void, Never>?
    /// Asks for a synchronization run (when the agent's turn ended, so its changes come without waiting).
    var requestSync: (@MainActor () -> Void)?
    /// Runs synchronization and returns when it ended (before a connection: the server's copy has to hold the notes).
    var syncPending: (@MainActor () async -> SyncReadiness)?
    /// Maps the paths of the server's working copy to the vault.
    var paths = RemotePathMapper()
}

/// The remote agent cannot be reached for a reason that is not an error of the link.
struct RemoteAgentLaunchError: Error, Equatable {
    let issue: RemoteAgentIssue
}

extension AgentBackend {
    /// The conversation talks to an ACP agent (a local process or a remote one).
    var usesACP: Bool {
        switch self {
        case .acp, .remote: true
        case .api: false
        }
    }
}

extension AgentPanelModel {
    // MARK: Choosing the agent

    /// The state of the connection to the remote agent of the conversation, for the strip above the composer.
    public var remoteConnection: RemoteAgentConnection { acp.remote.connection }

    /// A remote ACP agent of the settings that apply to this vault.
    func remoteAgent(_ id: String) -> RemoteACPAgentSetting? { effective.remoteAgents.first { $0.id == id } }

    /// The remote agents the header offers: the ones that are on in the settings. They work in the sandboxed build too
    /// (they need the network, not a process).
    public var remoteChoices: [AgentBackend] {
        let enabled = effective
        return enabled.remoteAgents.filter { enabled.isAgentEnabled(AgentChoiceKey.remote($0.id)) }.map {
            .remote($0.id)
        }
    }

    /// The name of the chosen remote agent as set in the settings.
    public var remoteAgentName: String? {
        guard case .remote(let id) = backend else { return nil }
        return remoteAgent(id)?.name
    }

    /// The name of a remote agent as set in the settings.
    public func remoteAgentTitle(_ id: String) -> String { remoteAgent(id)?.name ?? id }

    /// The agent was removed from the settings.
    func isMissingAgent(_ choice: AgentBackend) -> Bool {
        switch choice {
        case .acp(let id): acpAgent(id) == nil
        case .remote(let id): remoteAgent(id) == nil
        case .api: false
        }
    }

    /// What the panel can do with the chosen ACP agent; `nil` when the conversation is not with one. A remote agent
    /// works in the sandboxed build too (it needs the network, not a process).
    var acpAvailability: AgentAvailability? {
        switch backend {
        case .acp(let id):
            if acpAgent(id) == nil { return .acpAgentMissing }
            return isSandboxed ? .acpSandboxed : .ready
        case .remote(let id):
            return remoteAgent(id) == nil ? .acpAgentMissing : .ready
        case .api:
            return nil
        }
    }

    // MARK: Connecting

    /// Starts the agent of the conversation: a process for a local agent, a connection for a remote one.
    func launchACPAgent(context: AgentContext, turn: Int) async throws -> ACPLaunchedAgent {
        if case .remote(let id) = backend { return try await launchRemoteAgent(id, context: context, turn: turn) }
        guard !isSandboxed else { throw ACPError.launchFailed("sandboxed") }
        guard case .acp(let agentID) = backend,
            let command = await settings.launchCommand(for: agentID, vault: vault.id)
        else {
            throw ACPPanelError.agentMissing
        }
        return try await acpLauncher(command, vault.rootURL)
    }

    /// Opens the link to the remote agent and waits for the server to let the client in. The link connects only now,
    /// on a message: nothing is connected by itself. While it waits (the network is down, the server restarts) the
    /// states of the link are in `remoteConnection`.
    private func launchRemoteAgent(_ id: String, context: AgentContext, turn: Int) async throws -> ACPLaunchedAgent {
        guard let agent = remoteAgent(id) else { throw ACPPanelError.agentMissing }
        let endpoint: ACPRemoteEndpoint
        do {
            endpoint = try ACPRemoteEndpoint(address: agent.address, agentID: agent.agentID)
        } catch {
            let issue = RemoteAgentIssue.invalidAddress((error as? ACPRemoteAddressError) ?? .malformed)
            remoteConnection.show(issue)
            throw RemoteAgentLaunchError(issue: issue)
        }
        // The server builds its copy of the vault when the connection starts and never refreshes it: what was edited a
        // moment ago has to be on the server by then. Runs that end here are not the agent's work (the window of the
        // turn opens just before the prompt goes out, `runACP`), and the consumer of the runs has handled them by the time this returns (it was resumed
        // before this task was).
        try await synchronizeForConnection(context: context, turn: turn)
        acp.remote.paths.reset()
        let link = settings.panelRemoteLink(agent: id, vault: vault.id, endpoint: endpoint)
        if let old = acp.remote.link { Task { await old.close() } }
        acp.remote.link = link
        remoteConnection.follow(link)
        do {
            let transport = try await link.open()
            if turn != generation || isShutDown {
                if acp.remote.link === link { acp.remote.link = nil }
                await link.close()
                throw CancellationError()
            }
            acp.remote.target = RemoteTarget(
                id: id, address: agent.address, agentID: agent.agentID)
            acp.remote.freshness.copyMade()
            listenForConflicts(on: transport)
            return ACPLaunchedAgent(
                transport: transport, isRemote: true, terminate: { await transport.close() },
                hasServerNoteTools: transport.serverInfo.providesNoteTools)
        } catch {
            if acp.remote.link === link { acp.remote.link = nil }
            await link.close()
            throw error
        }
    }

    /// Puts the latest edits on the server and stops when the note of the message is not there (the server builds its
    /// copy when the connection starts and never refreshes it, so a connection made now would answer from an older one).
    /// Runs that end here are not the agent's work, and the consumer of the runs has handled them by the time this
    /// returns (it was resumed before this task was).
    func synchronizeBeforeRemoteUse(context: AgentContext, turn: Int) async throws {
        guard let syncPending = acp.remote.syncPending else { return }
        let readiness = await syncPending()
        await waitForHandledRuns()
        // `syncNow` does not pass a cancellation on to its run, so this can resume long after the conversation was
        // reset: it must not touch the link or the state of the conversation that has begun since.
        try checkStartIsCurrent(turn)
        switch readiness {
        case .failed, .notRun: throw RemoteAgentLaunchError(issue: .notSynchronized)
        case .ready, .failedFiles: break
        }
        acp.remote.freshness.record(unsynchronized: readiness.unsynchronized)
        try checkContextIsOnServer(context)
    }

    /// The reports of the runs that ended are handled by the task that listens to the feed. One `Task.yield` does not
    /// guarantee that it got its turn (the executor may order jobs by priority), so when the feed can tell how many
    /// reports it published, the wait lasts until the panel handled that many. The wait is bounded: a report that the
    /// feed dropped (its buffer is limited) is never handled.
    func waitForHandledRuns() async {
        guard let published = acp.remote.feedPublished else {
            await Task.yield()
            return
        }
        var hops = 0
        while acp.remote.feedBaseline + acp.remote.feedHandled < published(), hops < 400, !Task.isCancelled {
            // A yield alone may come back before the listener (it is resumed from the stream, on another hop).
            try? await Task.sleep(for: .milliseconds(5))
            hops += 1
        }
    }

    /// A start that was overtaken (the conversation was reset or the window closed meanwhile) ends here.
    func checkStartIsCurrent(_ turn: Int) throws {
        if turn != generation || isShutDown { throw CancellationError() }
    }

    /// The reason a start of the remote agent failed, worded for the panel; `nil` for any other failure.
    func remoteIssue(of error: any Error, run: ACPRun?) -> RemoteAgentIssue? {
        if let launch = error as? RemoteAgentLaunchError { return launch.issue }
        if let issue = RemoteAgentIssue(error) { return issue }
        if case .remote = backend, run == nil, case .disconnected? = error as? ACPError {
            // The server let the client in and the connection broke before the agent answered `initialize`.
            return .failure(.connectionLost)
        }
        return nil
    }

    /// The tool call of a remote agent with the server's paths replaced by those of the vault (for the local step cards).
    func mappedToolCall(_ call: ACPToolCall) -> ACPToolCall {
        guard case .remote = backend else { return call }
        let root = vault.rootURL
        return acp.remote.paths.map(call, vaultRoot: root) {
            FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
        }
    }

    // MARK: Lost connection

    /// The connection to the agent broke. The agent on the server is gone with it, and so is its session: the next
    /// message connects again and takes up the session with `session/load` when the agent can, otherwise the agent gets
    /// the conversation as context, the same as when the person switches to another agent. What goes out is what is
    /// allowed now: the transcript is checked against the excluded folders and the protected notes before every
    /// message (`endStaleTranscript`), so a conversation that holds text that may not go out has ended by then.
    func remoteConnectionLost(run: ACPRun, issue: RemoteAgentIssue = .sessionEnded) {
        guard !run.failureShown else { return }
        run.failureShown = true
        acp.remote.tracker.turnEnded()
        acp.remote.requestSync?()
        flushText()
        if !viewingOnly {
            conversation?.acpResume = conversation?.acpSessionID
            handoff = Self.handoffTurns(
                of: Array(entries[freshContextStart...]), limit: Self.handoffLimit(backend: backend, provider: provider)
            )
        }
        append(.failure(.remoteLink(issue)))
    }

    /// The conversation ended or another agent was chosen: the link is closed and nothing of it is shown any more.
    func endRemoteConversation() {
        acp.remote.conflictTask?.cancel()
        acp.remote.conflictTask = nil
        acp.remote.tracker.reset()
        acp.remote.paths.reset()
        acp.remote.freshness.reset()
        acp.remote.target = nil
        remoteConnection.reset()
        guard let link = acp.remote.link else { return }
        acp.remote.link = nil
        Task { await link.close() }
    }

    // MARK: What the agent changed on the server

    /// The turn of a remote agent begins: what the synchronization brings from now on may be its work. Called just
    /// before the prompt is sent, on every path (new message, retry, new, reused or renewed connection), after the
    /// synchronization and the checks of the context: what was brought before that is not the agent's, and a message
    /// that is not sent leaves no window open.
    func beginRemoteTurn() {
        if case .remote = backend { acp.remote.tracker.turnStarted() }
    }

    /// The agent ended its turn (the server has put its changes into the vault by now): the changes come with the next
    /// synchronization runs, which are asked for.
    func endRemoteTurn() {
        acp.remote.tracker.turnEnded()
        acp.remote.requestSync?()
    }

    /// Shows what the server says about the writes of the agent that ended in a conflict, as it comes (at the end of the
    /// turn, before the response that ends it): the card does not wait for the synchronization. The stream ends with the
    /// connection; a new connection listens anew.
    func listenForConflicts(on transport: ACPRemoteTransport) {
        acp.remote.conflictTask?.cancel()
        acp.remote.conflictTask = Task { [weak self] in
            for await conflict in transport.conflicts {
                guard let self, !isShutDown, !Task.isCancelled else { return }
                noteRemoteConflict(conflict)
            }
        }
    }

    /// The card "Not applied: the note changed meanwhile" of the turn. What the agent may not see is not shown (the
    /// server did not give it to the agent, so a path like that says nothing true), and a note named twice is shown once.
    func noteRemoteConflict(_ conflict: ACPRemoteConflict) {
        let access = AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders)
        guard access.canUse(conflict.path) else { return }
        // The copy is a note next to the original; where it is not usable the name is left out.
        let copy = conflict.copy.flatMap { access.canUse($0) ? $0 : nil }
        let item = AgentRemoteConflict(path: conflict.path, copy: copy, deleted: conflict.deleted)
        flushText()
        let turnStart = entries.lastIndex { if case .user = $0.kind { true } else { false } } ?? -1
        let existing = entries.indices.last { index in
            index > turnStart && { if case .remoteConflicts = entries[index].kind { true } else { false } }()
        }
        if let existing, case .remoteConflicts(let known) = entries[existing].kind {
            guard !known.contains(where: { $0.path == item.path }) else { return }
            entries[existing].kind = .remoteConflicts(known + [item])
        } else {
            append(.remoteConflicts([item]))
        }
    }

    /// Listens to the synchronization runs of the vault: what they bring from the server while a remote agent works (or
    /// right after) is shown as changed without approval. `requestSync` starts a run when the agent's turn ended.
    public func attachSyncRuns(
        _ runs: AsyncStream<SyncPull>, requestSync: (@MainActor () -> Void)? = nil,
        syncPending: (@MainActor () async -> SyncReadiness)? = nil,
        published: (@MainActor () -> Int)? = nil
    ) {
        acp.remote.feedTask?.cancel()
        acp.remote.requestSync = requestSync
        acp.remote.syncPending = syncPending
        acp.remote.feedPublished = published
        acp.remote.feedBaseline = published?() ?? 0
        acp.remote.feedHandled = 0
        acp.remote.feedTask = Task { [weak self] in
            for await run in runs {
                guard let self, !isShutDown else { return }
                handleSyncRun(run)
                acp.remote.feedHandled += 1
            }
        }
    }

    func handleSyncRun(_ run: SyncPull) {
        noteVaultChange(of: run)
        guard let pull = acp.remote.tracker.runEnded(run) else { return }
        // The server did not give the agent what it may not see, so a change there is not the agent's.
        let access = AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders)
        let paths = pull.paths.filter { access.canUse($0) }
        guard !paths.isEmpty || pull.wasReset else { return }
        flushText()
        noteRemoteChanges(paths, rescan: pull.wasReset)
    }

    /// The card "Changed without your approval" of the turn: the same card a local agent's changes outside ACP get.
    private func noteRemoteChanges(_ paths: [String], rescan: Bool) {
        let turnStart = entries.lastIndex { if case .user = $0.kind { true } else { false } } ?? -1
        let existing = entries.indices.last { index in
            index > turnStart && { if case .externalChanges = entries[index].kind { true } else { false } }()
        }
        if let existing, case .externalChanges(let known, let knownRescan) = entries[existing].kind {
            entries[existing].kind = .externalChanges(
                paths: known + paths.filter { !known.contains($0) }, rescan: knownRescan || rescan)
        } else {
            append(.externalChanges(paths: paths, rescan: rescan))
        }
    }
}

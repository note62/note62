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
    /// The rules the server was given when the link last connected.
    var policy: ACPRemotePolicy?
    /// Where the link last connected: a change of the address or the agent makes the connection stale.
    var target: RemoteTarget?
    var tracker = RemoteChangeTracker()
    /// Listens to the synchronization runs of the vault.
    var feedTask: Task<Void, Never>?
    /// Asks for a synchronization run (when the agent's turn ended, so its changes come without waiting).
    var requestSync: (@MainActor () -> Void)?
    /// Runs synchronization and returns when it ended (before a connection: the server's copy has to hold the notes).
    var syncPending: (@MainActor () async -> SyncReadiness)?
    /// Maps the paths of the server's working copy to the vault.
    var paths = RemotePathMapper()
    /// The vault changed here since the last synchronization that was waited for before a message.
    var localChanges = false
    /// Local edits were uploaded after the server made its copy of the vault (which it does not refresh).
    var snapshotStale = false
}

/// What a connection was made to.
struct RemoteTarget: Equatable {
    var id: String
    var address: String
    var agentID: String?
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
        case .api, .onDevice: false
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
        case .api, .onDevice: false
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
        case .api, .onDevice:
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
        // turn opens after), and the consumer of the runs has handled them by the time this returns (it was resumed
        // before this task was).
        try await synchronizeBeforeRemoteUse(context: context, turn: turn)
        acp.remote.paths.reset()
        acp.remote.snapshotStale = false
        acp.remote.localChanges = false
        beginRemoteTurn()
        let recorder = RemotePolicyRecorder()
        let link = settings.panelRemoteLink(agent: id, vault: vault.id, endpoint: endpoint, recorder: recorder)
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
            acp.remote.policy = recorder.policy
            acp.remote.target = RemoteTarget(id: id, address: agent.address, agentID: agent.agentID)
            return ACPLaunchedAgent(transport: transport, isRemote: true, terminate: { await transport.close() })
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
        await Task.yield()
        // `syncNow` does not pass a cancellation on to its run, so this can resume long after the conversation was
        // reset: it must not touch the link or the state of the conversation that has begun since.
        try checkStartIsCurrent(turn)
        if !readiness.allows(note: context.currentNote) { throw RemoteAgentLaunchError(issue: .notSynchronized) }
    }

    /// A message to a connection that is already open: the copy of the vault the server made when it connected does
    /// not hold what was edited here since. The edits are synchronized, and when some of them were uploaded the
    /// connection is made again (a fresh copy), the conversation going on with `session/load` or as context.
    func refreshRemoteSnapshot(_ run: ACPRun, context: AgentContext, turn: Int) async throws {
        guard run.launched.isRemote, acp.remote.localChanges, acp.remote.syncPending != nil else { return }
        // The flag is cleared only once the synchronization went through: after a failure the next message tries again
        // (otherwise it would go to the connection with the old copy).
        do {
            try await synchronizeBeforeRemoteUse(context: context, turn: turn)
        } catch {
            acp.remote.localChanges = true
            throw error
        }
        acp.remote.localChanges = false
        guard acp.remote.snapshotStale, acp.run === run else { return }
        // The message that is being sent is not part of what is handed over (it goes with the prompt).
        let last = entries.lastIndex { if case .user = $0.kind { true } else { false } } ?? entries.endIndex
        let earlier = entries[min(freshContextStart, last)..<last]
        conversation?.acpResume = conversation?.acpSessionID
        endACPConversation()
        handoff = Self.handoffTurns(
            of: Array(earlier), limit: Self.handoffLimit(backend: backend, provider: provider))
    }

    /// Notes what a run of the synchronization uploaded, while a connection is open that has its copy of the vault.
    private func noteUploads(_ run: SyncPull) {
        guard acp.run?.launched.isRemote == true else { return }
        let access = AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders)
        if run.uploaded.contains(where: access.canUse) { acp.remote.snapshotStale = true }
    }

    /// A start that was overtaken (the conversation was reset or the window closed meanwhile) ends here.
    private func checkStartIsCurrent(_ turn: Int) throws {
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

    /// The server was told another policy than the settings have now (changed while the agent was starting): the
    /// connection is made again, because the server keeps the policy of the connection.
    func remotePolicyChanged(_ launched: ACPLaunchedAgent) -> Bool {
        guard launched.isRemote, let told = acp.remote.policy else { return false }
        return told != settings.remotePolicy(for: vault.id) || remoteTargetIsOutdated
    }

    /// The address or the agent of the settings differ from what the connection that is being made went to
    /// (`applySettings()` cannot see a run that is not published yet).
    var remoteTargetIsOutdated: Bool {
        guard let told = acp.remote.target, case .remote(let id) = backend else { return false }
        guard let agent = remoteAgent(id) else { return true }
        return told != RemoteTarget(id: id, address: agent.address, agentID: agent.agentID)
    }

    /// The conversation ended or another agent was chosen: the link is closed and nothing of it is shown any more.
    func endRemoteConversation() {
        acp.remote.tracker.reset()
        acp.remote.paths.reset()
        acp.remote.localChanges = false
        acp.remote.snapshotStale = false
        acp.remote.policy = nil
        acp.remote.target = nil
        remoteConnection.reset()
        guard let link = acp.remote.link else { return }
        acp.remote.link = nil
        Task { await link.close() }
    }

    /// The address or the agent of the settings differ from what the connection was made to: messages would go to the
    /// old server. The connection ends and the conversation goes on with the next message, to the new one.
    func remoteTargetChanged(_ run: ACPRun) -> Bool {
        run.launched.isRemote && remoteTargetIsOutdated
    }

    /// Ends the running connection whose target changed (in the settings) and prepares the hand-over of the talk.
    @discardableResult
    func endRemoteRunIfTargetChanged() -> Bool {
        guard let run = acp.run, remoteTargetChanged(run) else { return false }
        if isRunning {
            resetConversation(notice: nil)
            return true
        }
        remoteConnectionLost(run: run, issue: .settingsChanged)
        // The session belongs to the old server: the new one gets the conversation as text.
        conversation?.acpResume = nil
        endACPConversation()
        return true
    }

    /// The permission level or the excluded folders differ from what the server was told: the connection does not learn
    /// about a change, so the conversation starts again and the next one connects with the new rules (docs/08).
    func endRemoteConversationIfRulesChanged() -> Bool {
        guard let run = acp.run, run.launched.isRemote, let told = acp.remote.policy,
            told != settings.remotePolicy(for: vault.id)
        else { return false }
        resetConversation(notice: entries.isEmpty ? nil : .permissionChanged)
        return true
    }

    // MARK: What the agent changed on the server

    /// The turn of a remote agent begins: what the synchronization brings from now on may be its work.
    func beginRemoteTurn() {
        if case .remote = backend { acp.remote.tracker.turnStarted() }
    }

    /// The agent ended its turn (the server has put its changes into the vault by now): the changes come with the next
    /// synchronization runs, which are asked for.
    func endRemoteTurn() {
        acp.remote.tracker.turnEnded()
        acp.remote.requestSync?()
    }

    /// Listens to the synchronization runs of the vault: what they bring from the server while a remote agent works (or
    /// right after) is shown as changed without approval. `requestSync` starts a run when the agent's turn ended.
    public func attachSyncRuns(
        _ runs: AsyncStream<SyncPull>, requestSync: (@MainActor () -> Void)? = nil,
        syncPending: (@MainActor () async -> SyncReadiness)? = nil
    ) {
        acp.remote.feedTask?.cancel()
        acp.remote.requestSync = requestSync
        acp.remote.syncPending = syncPending
        acp.remote.feedTask = Task { [weak self] in
            for await run in runs {
                guard let self, !isShutDown else { return }
                handleSyncRun(run)
            }
        }
    }

    func handleSyncRun(_ run: SyncPull) {
        noteUploads(run)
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

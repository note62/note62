import AgentKit
import Foundation

// One answer to "may the next message go to the connection that is open?" for a remote agent. A message goes to the
// open connection only when the target (the agent, its address and the rules) is what the settings say now, and the
// copy of the vault on the server is of the generation the vault has (`RemoteVaultFreshness`). Otherwise the
// connection is made again, with the conversation kept (`session/load`, or as context).

extension AgentPanelModel {
    // MARK: Changes of the vault

    /// The vault changed (any source): the copy that the server made earlier is out of date.
    func noteVaultChange() { acp.remote.freshness.changed() }

    /// The items of a report of the synchronization are changes of the vault, whatever their direction.
    func noteVaultChange(of run: SyncPull) {
        guard !run.isEmpty || !run.uploaded.isEmpty else { return }
        acp.remote.freshness.changed(fromReport: true)
    }

    // MARK: The target

    /// What the settings say the connection should go to now; `nil` when the agent is gone.
    func currentRemoteTarget() -> RemoteTarget? {
        guard case .remote(let id) = backend, let agent = remoteAgent(id) else { return nil }
        return RemoteTarget(
            id: id, address: agent.address, agentID: agent.agentID, policy: settings.remotePolicy(for: vault.id))
    }

    /// The agent or its address differ from what the connection was made to.
    var remoteEndpointDiffers: Bool {
        guard let told = acp.remote.target else { return false }
        guard let now = currentRemoteTarget() else { return true }
        return !told.sameEndpoint(as: now)
    }

    /// The rules differ from what the server was told (it does not learn of a change).
    var remoteRulesDiffer: Bool {
        guard let told = acp.remote.target, let now = currentRemoteTarget() else { return false }
        return told.policy != now.policy
    }

    /// The connection that is being made, or the open one, is not to what the settings say.
    var remoteTargetDiffers: Bool { remoteEndpointDiffers || remoteRulesDiffer }

    /// The server's copy lacks a change of the vault that came after it was made.
    var remoteCopyOutdated: Bool {
        acp.remote.syncPending != nil && acp.remote.freshness.copy != acp.remote.freshness.generation
    }

    // MARK: What a message attaches

    /// Every note a message names (the selection, the open note, the mentioned ones) has to be on the server: the
    /// connection keeps the files that the synchronization left off it (`RemoteVaultFreshness.unsynchronized`), valid
    /// for its generation, and each message is checked against them, a retry as well. A file that is mended changes the
    /// vault, so the generation moves and the next message synchronizes again.
    func checkContextIsOnServer(_ context: AgentContext) throws {
        let left = acp.remote.freshness.unsynchronized
        if !SyncReadiness.allows(context.mentionedPaths, left: left) {
            throw RemoteAgentLaunchError(issue: .notSynchronized)
        }
    }

    // MARK: Synchronizing

    /// The synchronization that a new connection begins with. What it reports is in the copy the server makes next.
    func synchronizeForConnection(context: AgentContext, turn: Int) async throws {
        acp.remote.freshness.beginConnect()
        do {
            try await synchronizeBeforeRemoteUse(context: context, turn: turn)
        } catch {
            acp.remote.freshness.connectSyncEnded(failed: true)
            throw error
        }
        acp.remote.freshness.connectSyncEnded(failed: false)
    }

    /// Before a message to an open connection: when its copy is not known to be the vault, the vault is synchronized,
    /// and when it still differs the connection is made again (a fresh copy), the conversation going on.
    func refreshRemoteSnapshot(_ run: ACPRun, context: AgentContext, turn: Int) async throws {
        guard run.launched.isRemote, acp.remote.syncPending != nil else { return }
        guard !acp.remote.freshness.isCurrent else {
            try checkContextIsOnServer(context)
            return
        }
        acp.remote.freshness.syncBegan()
        do {
            try await synchronizeBeforeRemoteUse(context: context, turn: turn)
        } catch {
            acp.remote.freshness.syncEnded(failed: true)
            throw error
        }
        acp.remote.freshness.syncEnded(failed: false)
        guard acp.run === run, !acp.remote.freshness.isCurrent else { return }
        // The message that is being sent is not part of what is handed over (it goes with the prompt).
        let last = entries.lastIndex { if case .user = $0.kind { true } else { false } } ?? entries.endIndex
        let earlier = entries[min(freshContextStart, last)..<last]
        conversation?.acpResume = conversation?.acpSessionID
        endACPConversation()
        handoff = Self.handoffTurns(
            of: Array(earlier), limit: Self.handoffLimit(backend: backend, provider: provider))
    }

    // MARK: Ending a connection that is not to the settings

    /// Ends the open connection whose agent or address changed (in the settings) and prepares the hand-over of the
    /// talk.
    @discardableResult
    func endRemoteRunIfTargetChanged() -> Bool {
        guard let run = acp.run, run.launched.isRemote, remoteEndpointDiffers else { return false }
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
        guard let run = acp.run, run.launched.isRemote, remoteRulesDiffer else { return false }
        resetConversation(notice: entries.isEmpty ? nil : .permissionChanged)
        return true
    }
}

extension AgentContext {
    /// The notes a prompt names: the selection's note, the open note and the mentioned ones.
    var mentionedPaths: [String] {
        [selection?.path, currentNote].compactMap { $0 } + attachedNotes
    }
}

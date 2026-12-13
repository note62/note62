import AgentKit
import Foundation
import VaultKit

// The state the panel keeps about an ACP agent (docs/08, "ACP klient"); the use of it is in `AgentPanelModel+ACP`.

/// A running agent: the process, the client and the session of the conversation.
@MainActor
final class ACPRun {
    let id: UUID
    let client: ACPClient
    let launched: ACPLaunchedAgent
    let sessionID: ACPSessionID
    let proposals: ProposalStore
    let excludedFolders: [String]
    /// Whether the agent was started with the right to propose changes (the permission level then).
    let allowsWrites: Bool
    /// The permission level the agent was started with: its mode and its answers to permission requests follow it.
    let level: AgentPermissionLevel
    /// The session was loaded again (`session/load`): the agent has the conversation, so it is not sent as text.
    let isRestored: Bool
    var eventTask: Task<Void, Never>?
    /// The failure of this agent was shown (the turn and the event of the connection both report it).
    var failureShown = false
    /// How many turns the stream has told the end of (`ACPEvent.turnEnded`).
    var endedTurns = 0
    /// The stream of events has ended: nothing more will arrive, so there is nothing to wait for.
    var eventsFinished = false

    init(
        id: UUID, client: ACPClient, launched: ACPLaunchedAgent, sessionID: ACPSessionID, proposals: ProposalStore,
        excludedFolders: [String], allowsWrites: Bool, level: AgentPermissionLevel, isRestored: Bool = false
    ) {
        self.id = id
        self.client = client
        self.launched = launched
        self.sessionID = sessionID
        self.proposals = proposals
        self.excludedFolders = excludedFolders
        self.allowsWrites = allowsWrites
        self.level = level
        self.isRestored = isRestored
    }
}

/// What the panel keeps about the ACP conversation.
@MainActor
final class ACPState {
    var run: ACPRun?
    /// The store of an agent that is gone: its proposals can still be shown as rejected.
    var lastProposals: ProposalStore?
    /// Permission requests the user has not answered, by the ID of their card.
    var permissionWaits: [UUID: CheckedContinuation<ACPPermissionDecision, Never>] = [:]
    /// Requests cancelled before their card was registered.
    var earlyCancelled: Set<UUID> = []
    /// The proposals that came from the agent's `fs/write_text_file`.
    var agentWrites: Set<UUID> = []
    /// The client of the last run, kept after the agent is gone: it still holds what the agent changed and can undo it.
    var changeClient: ACPClient?
    /// The undos that wait for the client, by card: a second click on the same card does nothing.
    var undoing: Set<UndoKey> = []
}

/// Hands the permission requests of the client to the panel: a card with the agent's choices, answered by the user.
final class ACPPermissionBridge: ACPPermissionHandler, @unchecked Sendable {
    private let model: @MainActor () -> AgentPanelModel?
    private let runID: UUID

    init(model: AgentPanelModel, runID: UUID) {
        self.model = { [weak model] in model }
        self.runID = runID
    }

    func decide(_ request: ACPPermissionRequest) async -> ACPPermissionDecision {
        let id = UUID()
        let model = model
        let runID = runID
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ACPPermissionDecision, Never>) in
                Task { @MainActor in
                    guard let panel = model() else {
                        continuation.resume(returning: .cancelled)
                        return
                    }
                    panel.registerPermission(id: id, request: request, runID: runID, continuation: continuation)
                }
            }
        } onCancel: {
            Task { @MainActor in model()?.resolvePermission(id: id, with: .cancelled) }
        }
    }
}

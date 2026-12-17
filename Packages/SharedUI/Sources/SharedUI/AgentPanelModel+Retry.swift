import AgentKit
import Foundation

/// Who a message went to. A retry is only allowed while the panel would send to exactly the same recipient: the
/// message is never redirected to another provider or agent without the person choosing it.
enum RetryRecipient: Equatable {
    case provider(ProviderChoice, baseURL: URL?)
    case device
    case acp(id: String, command: ACPAgentCommand)
    /// A remote agent at its address: a changed address or agent of the server is another recipient.
    case remote(id: String, address: String, agentID: String?)
}

/// The last message of the conversation as it was sent, kept for "Try Again".
struct RetryableTurn {
    /// The entry of the message in the transcript (a retry does not add another one).
    let userEntryID: Int
    let text: String
    let attached: AgentContext
    let recipient: RetryRecipient?
    /// The conversation the message belongs to (a new conversation makes it obsolete).
    let generation: Int
    /// The failure entry of the turn when it ended with one that a retry can follow; `nil` otherwise.
    var failureID: Int?
}

extension AgentPanelModel {
    /// Who a message would go to now; `nil` when the chosen agent or provider is gone or switched off.
    var currentRecipient: RetryRecipient? {
        let enabled = effective
        switch backend {
        case .acp(let id):
            guard !isSandboxed, enabled.isAgentEnabled(AgentChoiceKey.acp(id)), let agent = acpAgent(id) else {
                return nil
            }
            return .acp(id: id, command: agent.command)
        case .remote(let id):
            guard enabled.isAgentEnabled(AgentChoiceKey.remote(id)), let agent = remoteAgent(id) else { return nil }
            return .remote(id: id, address: agent.address, agentID: agent.agentID)
        case .onDevice:
            return enabled.isAgentEnabled(AgentChoiceKey.device) ? .device : nil
        case .api:
            guard enabled.isAgentEnabled(AgentChoiceKey.api(provider)) else { return nil }
            return .provider(provider, baseURL: selectionBox.value.baseURL)
        }
    }

    /// The turn a "Try Again" would send: the last message, when the transcript ends with the failure of its turn,
    /// nothing runs and the recipient is the one the message went to.
    var retryTarget: RetryableTurn? {
        guard !isRunning, !isShutDown, !viewingOnly, availability == .ready, let turn = retryableTurn,
            turn.generation == generation, let failureID = turn.failureID,
            let index = entries.lastIndex(where: { $0.id == failureID }),
            case .failure(let failure) = entries[index].kind, failure.allowsRetry,
            // Only the warning that the note could not be saved may follow the failure (it is not a new message).
            entries[(index + 1)...].allSatisfy({ $0.kind == .notice(.noteNotSaved) }),
            let recipient = currentRecipient, recipient == turn.recipient
        else { return nil }
        return turn
    }

    /// Whether the failure with this entry ID offers "Try Again".
    public func canRetry(failure entryID: Int) -> Bool {
        retryTarget?.failureID == entryID
    }

    /// Sends the last message again to the same agent or provider, in the same conversation, with the same context.
    /// The failure and the partial answer of the failed attempt leave the transcript; the message itself stays once.
    /// Does nothing when the retry is not offered (see `canRetry(failure:)`).
    public func retryLastMessage() {
        applySettings()
        leaveConversationThatCannotGoOn()
        guard let turn = retryTarget else { return }
        let unsaved = hasUnsavedEdits()
        guard willSend(nil) else {
            // The failure stays retryable: the warning is shown once and does not end the offer.
            if entries.last?.kind != .notice(.noteNotSaved) { append(.notice(.noteNotSaved)) }
            return
        }
        if unsaved { noteVaultChange() }
        _ = beginTurn(turn.text, attached: turn.attached, retrying: turn)
    }

    /// Starts a turn with the current agent. A retry (`retrying`) reuses the message that is in the transcript.
    /// Returns whether the turn started.
    func beginTurn(_ text: String, attached: AgentContext, retrying: RetryableTurn?) -> Bool {
        // An ACP agent has its own session (made in `runACP`); the direct API and the device model use `AgentSession`.
        var session: AgentSession?
        if !backend.usesACP {
            guard let prepared = try? prepareSession() else { return false }
            session = prepared
        }
        cancelRequested = false
        let userEntryID: Int
        if let retrying {
            dropFailedAttempt(of: retrying)
            userEntryID = retrying.userEntryID
            rebuildRemoteHandoff(before: retrying.userEntryID)
        } else {
            draft = ""
            imageAttachments = []
            fileAttachments = []
            imageNotice = nil
            append(
                .user(
                    text: text, note: attached.currentNote, selectionCharacters: attached.selection?.text.count))
            // Only the name, type and size of the attachments stay with the message (and in the history).
            if let last = entries.indices.last, !attached.attachmentInfo.isEmpty {
                entries[last].attachments = attached.attachmentInfo
                entries[last].isAttachmentAvailable = true
            }
            recordContext(attached)
            userEntryID = entries.last?.id ?? nextID
        }
        isRunning = true
        let turn = generation
        retryableTurn = RetryableTurn(
            userEntryID: userEntryID, text: text, attached: attached, recipient: currentRecipient, generation: turn)
        runTask = Task { [weak self] in
            if let session {
                await self?.run(text, context: attached, session: session, generation: turn)
            } else {
                await self?.runACP(text, context: attached, generation: turn)
            }
        }
        return true
    }

    /// A remote agent that has no connection now gets the conversation as context when it cannot load the session. What
    /// was kept when the connection broke holds the question of the failed attempt and the part of the answer that came,
    /// and the retry sends that question as the prompt and discards the part: the context is made again from the
    /// transcript as it stands, up to (not including) the question.
    private func rebuildRemoteHandoff(before userEntryID: Int) {
        guard case .remote = backend, acp.run == nil, !viewingOnly,
            let end = entries.firstIndex(where: { $0.id == userEntryID })
        else { return }
        handoff = Self.handoffTurns(
            of: Array(entries[min(freshContextStart, end)..<end]),
            limit: Self.handoffLimit(backend: backend, provider: provider))
    }

    /// Takes the failure and the answer that arrived before it out of the transcript (the attempt starts again).
    /// Steps, plans, proposals and notices stay: they happened.
    private func dropFailedAttempt(of turn: RetryableTurn) {
        guard let start = entries.firstIndex(where: { $0.id == turn.userEntryID }) else { return }
        let kept = entries[(start + 1)...].filter {
            switch $0.kind {
            case .assistant, .failure, .notice(.noteNotSaved): false
            default: true
            }
        }
        entries.replaceSubrange((start + 1)..., with: kept)
    }

    /// Remembers that the turn ended with this failure, when a retry can follow it.
    func noteTurnFailure() {
        guard let last = entries.last, case .failure(let failure) = last.kind, failure.allowsRetry else { return }
        retryableTurn?.failureID = last.id
    }
}

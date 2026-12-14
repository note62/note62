import AgentKit
import Foundation
import VaultKit

// The permission cards of an ACP agent and the proposals its client resolved itself (docs/08, "ACP klient").

extension AgentPanelModel {
    // MARK: Permission cards

    func cardIndex(_ id: UUID) -> Int? {
        entries.firstIndex { if case .permission(let card) = $0.kind { card.id == id } else { false } }
    }

    func registerPermission(
        id: UUID, request: ACPPermissionRequest, runID: UUID,
        continuation: CheckedContinuation<ACPPermissionDecision, Never>
    ) {
        guard acp.run?.id == runID, !isShutDown, acp.earlyCancelled.remove(id) == nil else {
            continuation.resume(returning: .cancelled)
            return
        }
        flushText()
        let call = request.toolCall
        let options = request.options.map { option -> AgentPermissionCard.Option in
            let allows = option.kind == .allowOnce || option.kind == .allowAlways
            return AgentPermissionCard.Option(id: option.id, name: option.name, allows: allows)
        }
        acp.permissionWaits[id] = continuation
        append(
            .permission(
                AgentPermissionCard(
                    id: id, title: call.title ?? call.name ?? "", kind: AgentToolCard.Kind(call.kind), options: options,
                    state: .pending, detail: Self.permissionDetail(call))))
    }

    /// The user chose one of the options the agent offered.
    public func answerPermission(_ card: UUID, option: String) {
        guard let index = cardIndex(card), case .permission(var value) = entries[index].kind,
            value.options.contains(where: { $0.id == option })
        else { return }
        guard let continuation = acp.permissionWaits.removeValue(forKey: card) else { return }
        value.state = .chosen(optionID: option)
        entries[index].kind = .permission(value)
        continuation.resume(returning: .selected(optionID: option))
    }

    /// The question was cancelled (the turn was cancelled, the agent went away): the card shows it.
    func resolvePermission(id: UUID, with decision: ACPPermissionDecision) {
        guard let continuation = acp.permissionWaits.removeValue(forKey: id) else {
            // The cancel came before the card was registered.
            if cardIndex(id) == nil { acp.earlyCancelled.insert(id) }
            return
        }
        if let index = cardIndex(id), case .permission(var card) = entries[index].kind {
            card.state = .cancelled
            entries[index].kind = .permission(card)
        }
        continuation.resume(returning: decision)
    }

    /// The conversation ends: what still waits for an answer is answered as cancelled. The card must not stay
    /// "pending" in a conversation that nobody can answer any more.
    func cancelOpenPermissions() {
        for (id, wait) in acp.permissionWaits {
            if let index = cardIndex(id), case .permission(var card) = entries[index].kind {
                card.state = .cancelled
                entries[index].kind = .permission(card)
            }
            wait.resume(returning: .cancelled)
        }
    }

    // MARK: Proposals

    /// Shows what became of proposals the agent's client resolved itself (a cancelled turn, an agent that is gone).
    func syncProposals() async {
        guard let store = activeProposals else { return }
        for entry in entries {
            guard case .proposal(let proposal, let problem, let busy) = entry.kind, proposal.status == .pending,
                let fresh = await store.proposal(id: proposal.id), fresh.status != .pending,
                let index = proposalIndex(proposal.id)
            else { continue }
            entries[index].kind = .proposal(fresh, problem: problem, isBusy: busy)
        }
    }

    /// The command, or the paths, of a request (shortened): what the person is allowing.
    static func permissionDetail(_ call: ACPToolCall) -> String? {
        if let command = AgentStepDescriber.commandString(call.rawInput) {
            return command
        }
        let paths = AgentStepDescriber.targetPaths(of: call)
        return paths.isEmpty ? nil : paths.joined(separator: "\n")
    }
}

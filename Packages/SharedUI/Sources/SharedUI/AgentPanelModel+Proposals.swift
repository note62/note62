import AgentKit
import Foundation
import VaultKit

extension AgentPanelModel {
    // MARK: Proposals

    /// Approves a proposal: the note is written (atomically, and only if it is still what the proposal saw).
    public func approve(_ id: UUID) async {
        // The excluded folders may have changed while the panel was not on screen (nothing watched the settings):
        // a proposal of the old conversation must not be written into a folder that is excluded now.
        applySettings()
        // The store compares the proposal with the file: what was typed in the note must be in the file first.
        if let index = proposalIndex(id), case .proposal(let proposal, _, false) = entries[index].kind {
            guard willSend(proposal.path) else {
                entries[index].kind = .proposal(proposal, problem: .noteNotSaved, isBusy: false)
                return
            }
        }
        await resolve(id) { store in _ = try await store.approve(id: id) }
    }

    public func reject(_ id: UUID) async {
        await resolve(id) { store in try await store.reject(id: id) }
    }

    func resolve(_ id: UUID, _ action: (ProposalStore) async throws -> Void) async {
        guard let index = proposalIndex(id), case .proposal(_, _, false) = entries[index].kind else { return }
        // The proposal lives in the store of the conversation or in the one of the quick actions.
        var holder = activeProposals
        if await holder?.proposal(id: id) == nil { holder = quickProposals }
        guard let store = holder else { return }
        let turn = generation
        setBusy(id, true)
        var problem: ProposalProblem?
        do {
            try await action(store)
        } catch let error as ProposalError {
            switch error {
            case .notAllowed: problem = .notAllowed
            case .vault(let failure): problem = .writeFailed("\(failure)")
            case .conflict, .alreadyResolved, .unknownProposal: break
            }
        } catch {
            problem = .writeFailed((error as NSError).localizedDescription)
        }
        // The store is the truth: it says whether the proposal is applied, rejected or conflicted.
        guard turn == generation, let fresh = await store.proposal(id: id), turn == generation,
            let position = proposalIndex(id)
        else { return }
        entries[position].kind = .proposal(fresh, problem: problem, isBusy: false)
        // A note the agent created exists now, and its text is in the conversation.
        if fresh.status == .applied { recordProposal(fresh) }
        scheduleHistorySave()
    }

    func proposalIndex(_ id: UUID) -> Int? {
        entries.firstIndex { if case .proposal(let proposal, _, _) = $0.kind { proposal.id == id } else { false } }
    }

    func setBusy(_ id: UUID, _ busy: Bool) {
        guard let index = proposalIndex(id), case .proposal(let proposal, let problem, _) = entries[index].kind else {
            return
        }
        entries[index].kind = .proposal(proposal, problem: problem, isBusy: busy)
    }
}

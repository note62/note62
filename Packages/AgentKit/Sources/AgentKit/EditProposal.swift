import Foundation
import VaultKit

public enum ProposalKind: Sendable, Hashable {
    /// A change of an existing note.
    case edit
    /// A new note.
    case create
}

public enum ProposalStatus: Sendable, Hashable {
    case pending
    case applied
    case rejected
    /// The file changed after the proposal was made, so it was not applied.
    case conflicted
}

/// A change the agent suggests. Nothing is written until the user approves it.
public struct EditProposal: Sendable, Hashable, Identifiable {
    public let id: UUID
    public let kind: ProposalKind
    /// Vault-relative path of the note.
    public let path: String
    /// What the agent says the change does.
    public let summary: String
    /// The note as the proposal saw it (normalized, see `NoteText`); empty for a new note.
    public let baseText: String
    /// The note after the change (normalized).
    public let proposedText: String
    public internal(set) var status: ProposalStatus

    /// The line diff for the approval card.
    public var diff: [DiffLine] { LineDiff.compute(old: baseText, new: proposedText) }
}

public enum ProposalError: Error, Equatable, Sendable {
    case unknownProposal
    /// The proposal was approved or rejected before.
    case alreadyResolved
    /// The note changed since the proposal was made (or, for a new note, it exists now). Nothing was written.
    case conflict(String)
    /// The path is locked, ignored, excluded from agents or not a Markdown note. Nothing was written.
    case notAllowed(String)
    case vault(VaultError)
}

/// The proposals of a conversation and the one place that writes them: atomically through
/// `Vault.replaceNote(_:at:ifUnchangedFrom:)` (a note) or `Vault.createFile` (a new note), which check at the moment of
/// the write that the file is still what the proposal saw.
public actor ProposalStore {
    private let access: AgentNoteAccess
    private var items: [EditProposal] = []
    /// Test hook: runs after the first check and right before the write, where a concurrent writer could get in.
    var beforeWrite: (@Sendable () -> Void)?

    func setBeforeWrite(_ hook: (@Sendable () -> Void)?) {
        beforeWrite = hook
    }

    public init(vault: Vault, excludedFolders: [String] = []) {
        access = AgentNoteAccess(vault: vault, excludedFolders: excludedFolders)
    }

    init(access: AgentNoteAccess) {
        self.access = access
    }

    public var proposals: [EditProposal] { items }
    public var pending: [EditProposal] { items.filter { $0.status == .pending } }

    public func proposal(id: UUID) -> EditProposal? {
        items.first { $0.id == id }
    }

    /// Records a proposal. The caller (a tool) has checked the path and made the texts.
    func add(kind: ProposalKind, path: String, summary: String, base: String, proposed: String) -> EditProposal {
        let proposal = EditProposal(
            id: UUID(), kind: kind, path: path, summary: summary, baseText: base, proposedText: proposed,
            status: .pending)
        items.append(proposal)
        return proposal
    }

    public func reject(id: UUID) throws {
        let index = try pendingIndex(id)
        items[index].status = .rejected
    }

    /// Applies a proposal. `editedText` is the text the user changed by hand before approving (it replaces the
    /// proposed text). Returns the proposal with its new status.
    ///
    /// The note is read again right before the write; if it differs from the text the proposal was made against
    /// (a new note: if it exists), nothing is written and the proposal becomes `.conflicted`.
    @discardableResult
    public func approve(id: UUID, editedText: String? = nil) throws -> EditProposal {
        let index = try pendingIndex(id)
        let proposal = items[index]
        guard access.canUse(proposal.path) else { throw ProposalError.notAllowed(proposal.path) }

        let current: String?
        do {
            current = try access.vault.readNote(at: proposal.path)
        } catch VaultError.notFound {
            current = nil
        } catch let error as VaultError {
            throw ProposalError.vault(error)
        }
        switch proposal.kind {
        case .edit:
            guard let current, NoteText.normalized(current) == proposal.baseText else {
                items[index].status = .conflicted
                throw ProposalError.conflict(proposal.path)
            }
        case .create:
            guard current == nil else {
                items[index].status = .conflicted
                throw ProposalError.conflict(proposal.path)
            }
        }
        beforeWrite?()
        do {
            switch proposal.kind {
            case .edit:
                // Replaced only while the note is still what the proposal saw, checked at the moment of the
                // replacement, not before it (`Vault.replaceNote(_:at:ifUnchangedFrom:)`).
                let text = NoteText.normalized(editedText ?? proposal.proposedText)
                try access.vault.replaceNote(text, at: proposal.path, ifUnchangedFrom: proposal.baseText)
            case .create:
                // Published only while the path is free (no replacing rename), so a note that appeared in the
                // meantime (an editor, sync) is never overwritten. A locked note of that name counts as taken.
                guard !access.isPresent(proposal.path + Vault.lockedSuffix) else {
                    items[index].status = .conflicted
                    throw ProposalError.conflict(proposal.path)
                }
                let text = NoteText.normalized(editedText ?? proposal.proposedText)
                try access.vault.createFile(Data(text.utf8), at: proposal.path)
            }
        } catch VaultError.alreadyExists, VaultError.conflict {
            items[index].status = .conflicted
            throw ProposalError.conflict(proposal.path)
        } catch let error as VaultError {
            throw ProposalError.vault(error)
        }
        items[index].status = .applied
        return items[index]
    }

    private func pendingIndex(_ id: UUID) throws -> Int {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw ProposalError.unknownProposal }
        guard items[index].status == .pending else { throw ProposalError.alreadyResolved }
        return index
    }
}

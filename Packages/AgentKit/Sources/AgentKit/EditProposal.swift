import Foundation
import IndexKit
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

/// A change the agent made, or suggests: the agent of the direct API writes at once (`ProposalStore.write`, docs/08),
/// a change that a person asked for with a quick action waits until the user approves it.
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

    /// Makes a proposal from what was saved (the panel restores a stored conversation). It is not in any
    /// `ProposalStore`, so it cannot be approved.
    public init(
        id: UUID, kind: ProposalKind, path: String, summary: String, baseText: String, proposedText: String,
        status: ProposalStatus
    ) {
        self.id = id
        self.kind = kind
        self.path = path
        self.summary = summary
        self.baseText = baseText
        self.proposedText = proposedText
        self.status = status
    }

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
    private var waiters: [UUID: [UUID: CheckedContinuation<ProposalStatus, Never>]] = [:]
    /// Test hook: runs after the first check and right before the write, where a concurrent writer could get in.
    var beforeWrite: (@Sendable () -> Void)?

    /// Test hook: runs at the start of `reject(id:)`, to delay a rejection.
    var beforeReject: (@Sendable () async -> Void)?

    func setBeforeReject(_ hook: (@Sendable () async -> Void)?) {
        beforeReject = hook
    }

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

    /// The text of a note as a proposal would see it (normalized), for a caller that makes a change itself instead of a
    /// model with tools (the quick actions). Throws `ProposalError.notAllowed` for a path the agent must not use
    /// (locked, ignored, excluded, not Markdown) or a note that cannot be read.
    public func currentText(of path: String, maxBytes: Int = 4 * 1_048_576) throws -> String {
        guard access.canUse(path) else { throw ProposalError.notAllowed(path) }
        do {
            return NoteText.normalized(try access.readText(path, maxBytes: maxBytes))
        } catch {
            throw ProposalError.notAllowed(path)
        }
    }

    /// Records a change of a note that the caller made against `base` (the result of `currentText(of:)`). Nothing is
    /// written: the proposal waits for approval, and `approve` checks that the note still is `base`.
    public func propose(path: String, summary: String, base: String, proposed: String) throws -> EditProposal {
        guard access.canUse(path) else { throw ProposalError.notAllowed(path) }
        return add(
            kind: .edit, path: path, summary: String(summary.prefix(500)), base: NoteText.normalized(base),
            proposed: NoteText.normalized(proposed))
    }

    /// Writes a change of the agent at once, without a question (the direct API's agent works like an ACP agent, docs/08
    /// "Plná práva"). The change is recorded like a proposal, so the panel shows the diff, and applied through the same
    /// checks as `approve`: the path is still allowed, the note is still what the agent read, and nothing is replaced
    /// that appeared meanwhile. A change that cannot be written is left as `.conflicted` or `.rejected` and thrown.
    @discardableResult
    func write(
        kind: ProposalKind, path: String, summary: String, base: String, proposed: String
    ) throws -> EditProposal {
        let proposal = add(kind: kind, path: path, summary: summary, base: base, proposed: proposed)
        do {
            return try approve(id: proposal.id)
        } catch {
            if let index = items.firstIndex(where: { $0.id == proposal.id }), items[index].status == .pending {
                setStatus(.rejected, at: index)
            }
            throw error
        }
    }

    public func reject(id: UUID) async throws {
        await beforeReject?()
        let index = try pendingIndex(id)
        setStatus(.rejected, at: index)
    }

    /// Waits until the proposal is no longer pending (applied, rejected or conflicted) and returns its status.
    /// Returns `nil` for an unknown proposal. Cancelling the waiting task returns the current status (`.pending`)
    /// and leaves the proposal alone.
    public func waitForResolution(id: UUID) async -> ProposalStatus? {
        guard items.contains(where: { $0.id == id }) else { return nil }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ProposalStatus, Never>) in
                let status = items.first { $0.id == id }?.status ?? .pending
                if status != .pending || Task.isCancelled {
                    continuation.resume(returning: status)
                } else {
                    waiters[id, default: [:]][waiterID] = continuation
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(proposal: id, waiter: waiterID) }
        }
    }

    private func cancelWaiter(proposal: UUID, waiter: UUID) {
        guard let continuation = waiters[proposal]?.removeValue(forKey: waiter) else { return }
        if waiters[proposal]?.isEmpty == true { waiters[proposal] = nil }
        continuation.resume(returning: items.first { $0.id == proposal }?.status ?? .pending)
    }

    private func setStatus(_ status: ProposalStatus, at index: Int) {
        items[index].status = status
        let id = items[index].id
        guard let pending = waiters.removeValue(forKey: id) else { return }
        for continuation in pending.values { continuation.resume(returning: status) }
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
                setStatus(.conflicted, at: index)
                throw ProposalError.conflict(proposal.path)
            }
        case .create:
            guard current == nil else {
                setStatus(.conflicted, at: index)
                throw ProposalError.conflict(proposal.path)
            }
        }
        beforeWrite?()
        do {
            switch proposal.kind {
            case .edit:
                // Replaced only while the note is still what the proposal saw, checked at the moment of the
                // replacement, not before it (`Vault.replaceNoteKeepingForm(_:at:ifUnchangedFrom:)`, which keeps the
                // BOM and the line endings of the note and decides about the end of the file itself).
                // The note keeps its stable ID also when the edited text dropped it (docs/02).
                let text = StableNoteID.keepingID(of: proposal.baseText, in: editedText ?? proposal.proposedText)
                try access.vault.replaceNoteKeepingForm(text, at: proposal.path, ifUnchangedFrom: proposal.baseText)
            case .create:
                // Published only while the path is free (no replacing rename), so a note that appeared in the
                // meantime (an editor, sync) is never overwritten. A locked note of that name counts as taken.
                guard !access.isPresent(proposal.path + Vault.lockedSuffix) else {
                    setStatus(.conflicted, at: index)
                    throw ProposalError.conflict(proposal.path)
                }
                var text = NoteText.normalized(editedText ?? proposal.proposedText)
                // A new note gets its stable ID when the proposal has none (note62d does not assign IDs, docs/02).
                if proposal.path.lowercased().hasSuffix(".md"), !StableNoteID.hasValidID(text) {
                    text = StableNoteID.newNote(text)
                }
                try access.vault.createFile(Data(text.utf8), at: proposal.path)
            }
        } catch VaultError.alreadyExists, VaultError.conflict {
            setStatus(.conflicted, at: index)
            throw ProposalError.conflict(proposal.path)
        } catch VaultError.notFound where proposal.kind == .edit {
            // The note was deleted or locked after the first check: the edit target is gone, a terminal conflict.
            setStatus(.conflicted, at: index)
            throw ProposalError.conflict(proposal.path)
        } catch let error as VaultError {
            throw ProposalError.vault(error)
        }
        setStatus(.applied, at: index)
        return items[index]
    }

    private func pendingIndex(_ id: UUID) throws -> Int {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw ProposalError.unknownProposal }
        guard items[index].status == .pending else { throw ProposalError.alreadyResolved }
        return index
    }
}

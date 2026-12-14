import AgentKit
import Foundation
import VaultKit

// What the panel does about an ACP agent that writes with its own tools (docs/08, "Zápis mimo Note62"): the requests
// the permission level refuses, the warning when the agent could not be restricted, and the diffs with the way back.
// The protocol and the comparison of files are in `ACPClient`; this file only turns them into entries of the panel.

extension AgentPanelModel {
    /// Changes whenever the transcript on screen is another one (a conversation was opened, closed or reset): what
    /// waited for the main actor must not write into the transcript that is there after it.
    var transcriptEpoch: Int { shownIDs.epoch }

    /// The handler of the permission requests of a run: the level of the settings first, the person second.
    func levelHandler(wrapping bridge: ACPPermissionBridge, level: AgentPermissionLevel) -> ACPLevelPermissionHandler {
        ACPLevelPermissionHandler(
            inner: bridge, level: level,
            visibility: { [weak self] in await MainActor.run { self?.stepVisibility() } },
            denied: { [weak self] reason in await MainActor.run { self?.noteRefusedWrite(reason) } })
    }

    /// Says once in a row that a request of the agent was refused (the agent may ask again and again).
    func noteRefusedWrite(_ reason: ACPPermissionDenial) {
        flushText()
        if let last = entries.last, case .notice(.agentWriteRefused(let known)) = last.kind, known == reason { return }
        append(.notice(.agentWriteRefused(reason)))
    }

    /// Tells that the agent has modes but could not be put into one that does not write without asking. An agent with no
    /// modes at all is covered by the note of the empty panel and the settings, not by a notice on every conversation.
    func noteRestriction(_ result: ACPModeRestriction) {
        guard case .notEnforced(let reason) = result, reason != .noModes else { return }
        append(.notice(.agentNotRestricted(acpAgentName ?? "")))
    }

    /// Says that the comparison of the vault failed, so nothing is known about the notes the agent changed.
    func noteChangesUnknown() {
        flushText()
        append(.notice(.agentChangesUnknown))
    }

    func noteModeLeft(restored: Bool) {
        flushText()
        // An agent that leaves its mode again and again is told once in a row.
        if let last = entries.last, case .notice(.agentModeLeft(let known)) = last.kind, known == restored { return }
        append(.notice(.agentModeLeft(restored: restored)))
    }

    /// A new turn replaces what Note62 keeps for the undo: the cards of the turns before it no longer offer it.
    func expireChangeCards() {
        for index in entries.indices {
            if case .fileChange(var change) = entries[index].kind, change.state == .pending {
                change.state = .expired
                entries[index].kind = .fileChange(change)
            }
        }
    }

    /// The notes the agent changed with its own tools: one entry each, with the diff.
    func noteSettledChanges(_ changes: [ACPFileChange]) {
        flushText()
        // A note may have been locked after the comparison read it: its diff is not shown, a card in place of it
        // included (the protection of the conversation cannot know it, the note was not in the evidence yet).
        let shown = changes.filter { !isProtectedNow($0.path) }
        for change in shown {
            if let index = entries.indices.last(where: { index in
                if case .fileChange(let known) = entries[index].kind { known.path == change.path } else { false }
            }), case .fileChange(let known) = entries[index].kind, known.state == .pending {
                entries[index].kind = .fileChange(AgentFileChange(change))
                // Replaced in place, so `append` did not see it: the new diff holds text of the note as well.
                recordChange(change.kind, path: change.path)
            } else {
                append(.fileChange(AgentFileChange(change)))
            }
        }
        noteExternalPaths(changes.map(\.path))
    }

    /// Whether the note is protected now (locked, or in a protected folder), by what the vault session says and by the
    /// locked file on the disk.
    func isProtectedNow(_ path: String) -> Bool {
        let twin = vault.rootURL.appendingPathComponent(ConversationEvidence.plain(path) + Vault.lockedSuffix)
        if FileManager.default.fileExists(atPath: twin.path) { return true }
        let protected = protectedPaths()
        guard !protected.isEmpty else { return false }
        var evidence = ConversationEvidence()
        evidence.add(path)
        // Only the notes and folders named: what is new to the conversation is not the question here.
        return evidence.isAffected(
            protected: protected, started: ProtectionDigest.set(protected), exists: { _ in true })
    }

    /// Puts a note the agent changed back as it was before the turn. The note must still be what the diff shows.
    public func undoChange(path: String) async {
        guard let client = acp.changeClient,
            let index = entries.indices.last(where: { index in
                if case .fileChange(let known) = entries[index].kind { known.path == path } else { false }
            }),
            case .fileChange(var change) = entries[index].kind, change.state == .pending, change.isRevertible
        else { return }
        // The person may open another conversation while the undo runs: the result belongs to this card only.
        let epoch = transcriptEpoch
        let entryID = entries[index].id
        // A second click while the first undo waits for the client is refused (the first sets the state).
        let key = UndoKey(epoch: epoch, entryID: entryID)
        guard acp.undoing.insert(key).inserted else { return }
        defer { acp.undoing.remove(key) }
        do {
            try await client.revert(path: path)
            change.state = .undone
        } catch ACPRevertError.conflict {
            change.state = .conflict
        } catch ACPRevertError.notAvailable {
            change.state = .expired
        } catch {
            change.state = .failed
        }
        // The entries may have been replaced while the undo ran: the same conversation and the same card, or nothing.
        guard transcriptEpoch == epoch,
            let current = entries.indices.first(where: { entries[$0].id == entryID }),
            case .fileChange(let known) = entries[current].kind, known.path == path
        else { return }
        entries[current].kind = .fileChange(change)
    }
}

/// An undo that is running: the card of one conversation.
struct UndoKey: Hashable {
    let epoch: Int
    let entryID: Int
}

/// What goes wrong before a conversation with an ACP agent starts.
enum ACPPanelError: Error, Equatable {
    case agentMissing
}

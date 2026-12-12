import AgentKit
import Foundation
import VaultKit

// What the text of the open conversation holds (docs/16): the notes whose text entered it. Every way a note gets in is
// recorded here or in `append` (a message that names a note, a proposal of a change), never by the callers one by one.

extension AgentPanelModel {
    /// The notes the person attached to a message: their text goes to the agent.
    func recordContext(_ attached: AgentContext) {
        guard conversation != nil else { return }
        if let note = attached.currentNote { conversation?.evidence.add(note) }
        if let selection = attached.selection { conversation?.evidence.add(selection.path) }
        conversation?.evidence.add(contentsOf: attached.attachedNotes)
        scheduleHistorySave()
    }

    /// What an entry that is added to the transcript says about the notes in it: a message names the note it carries (or
    /// the one of the selection), and a proposal of a change holds the text of its note (a new note only once it is
    /// applied: it did not exist before).
    func recordEvidence(ofNew kind: AgentChatEntry.Kind) {
        guard conversation != nil else { return }
        switch kind {
        case .user(_, let note, _):
            if let note { conversation?.evidence.add(note) }
        case .proposal(let proposal, _, _):
            recordProposal(proposal)
        default:
            break
        }
    }

    func recordProposal(_ proposal: EditProposal) {
        guard proposal.kind == .edit || proposal.status == .applied else { return }
        recordEvidence([proposal.path])
    }

    func recordEvidence(_ paths: [String]) {
        guard conversation != nil, !paths.isEmpty else { return }
        conversation?.evidence.add(contentsOf: paths)
        scheduleHistorySave()
    }

    /// What a call of an ACP agent put into the conversation, with a path that is a folder counting as a read of any
    /// note (the agent may list or read what is in it).
    func evidence(of card: AgentToolCard, input: JSONValue?, step: AgentStep) -> (named: [String], unknown: Bool) {
        let result = namedEvidence(of: card, input: input, step: step)
        // A listing of names reads no text.
        let tool = AgentStepDescriber.note62Tool([card.name, card.title])
        if tool == "list_notes" || tool == "list_tags" { return result }
        let root = vault.rootURL
        let hasFolder = result.named.contains { path in
            var isDirectory: ObjCBool = false
            let url = root.appendingPathComponent(path)
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
        }
        return (result.named, result.unknown || hasFolder)
    }

    /// The path in the vault for an absolute path of the agent, also when it goes through a symbolic link or differs in
    /// the case of the letters (the same file on a volume that does not tell them apart). A path that is outside the vault
    /// in both readings is `nil`: it holds no note, so it is no evidence (nothing is sealed for it).
    static func vaultPath(ofAbsolute path: String, root: URL) -> String? {
        if let direct = relativePath(path, root: root) { return direct }
        guard path.hasPrefix("/") else { return nil }
        let base = VaultPath.components(root.resolvingSymlinksInPath().path)
        let parts = VaultPath.components(URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        guard parts.count > base.count,
            zip(parts, base).allSatisfy({ $0.caseInsensitiveCompare($1) == .orderedSame })
        else { return nil }
        return parts.dropFirst(base.count).joined(separator: "/")
    }

    /// What a call of an ACP agent put into the conversation: the notes it names, and whether it may have read others.
    /// A call the agent may not make (a protected note) read nothing.
    private func namedEvidence(of card: AgentToolCard, input: JSONValue?, step: AgentStep) -> (
        named: [String], unknown: Bool
    ) {
        if step.isProtected { return ([], false) }
        var named = card.locations.compactMap { Self.vaultPath(ofAbsolute: $0, root: vault.rootURL) }
        // The path the agent named in the arguments, when the update has no locations.
        var givenPaths = card.locations
        for key in ["path", "file_path", "filePath", "notebook_path"] {
            guard let value = input?[key]?.stringValue, !value.isEmpty else { continue }
            givenPaths.append(value)
            if card.locations.isEmpty {
                named.append(
                    value.hasPrefix("/") ? Self.vaultPath(ofAbsolute: value, root: vault.rootURL) ?? "" : value)
            }
        }
        named.removeAll { $0.isEmpty }
        if let tool = AgentStepDescriber.note62Tool([card.name, card.title]) {
            switch tool {
            case "read_note", "propose_edit", "get_backlinks":
                return (named, named.isEmpty)
            case "list_notes", "list_tags":
                // Names only.
                return (named, false)
            case "create_note":
                // A note that does not exist yet: it is recorded when the proposal is applied.
                return ([], false)
            default:
                return (named, true)
            }
        }
        switch card.kind {
        case .fetch, .think: return ([], false)
        case .delete, .move: return (named, false)
        case .search, .execute: return (named, true)
        case .read, .edit, .other: return (named, givenPaths.isEmpty)
        }
    }

    /// The evidence of the open conversation as it is now: the notes, and open ended when a call of the agent may have read
    /// notes it does not name.
    func currentEvidence(_ state: ConversationState) -> ConversationEvidence {
        var evidence = state.evidence
        let unknown = entries.contains {
            if case .toolCall(let card) = $0.kind { card.evidenceUnknown && card.status != .pending } else { false }
        }
        if unknown { evidence.isOpenEnded = true }
        return evidence
    }
}

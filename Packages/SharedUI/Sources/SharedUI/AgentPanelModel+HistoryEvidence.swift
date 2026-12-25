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
        // A file of the vault goes to the agent (as content or as a link): its text may be quoted without a read event.
        if !attached.files.isEmpty {
            let access = AgentNoteAccess(vault: vault, excludedFolders: effective.excludedFolders)
            conversation?.evidence.add(
                contentsOf: attached.files.compactMap { $0.source.flatMap(access.vaultPath(of:)) })
        }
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
            // The rules of the vault are in the system prompt of the direct API.
            if !backend.usesACP, let paths = built?.vaultRulePaths { conversation?.evidence.add(contentsOf: paths) }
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

    /// The notes a path of the agent (absolute, relative to the vault, with `~` or `file://`) names, read as the steps
    /// read it (symbolic links, the case of the letters); both the path as given and the one a symbolic link inside the
    /// vault leads to. `unrecognized` is a path that cannot be placed: a relative one that leaves the vault, the vault
    /// itself, `~name`, or an absolute one outside the vault that does not exist on this machine (an agent in a
    /// container sees the vault under another path). An absolute path that exists and is another file than the vault's
    /// holds no note of it, so it is no evidence (nothing is sealed for it); a path the agent may not see reads nothing.
    static func evidencePath(_ raw: String, visibility: AgentStepVisibility) -> (paths: [String], unrecognized: Bool) {
        var target = AgentStepDescriber.target(path: raw, folder: false, visibility)
        if target == .outsideVault {
            switch outsidePath(raw, visibility: visibility) {
            case .placed(let found): target = found
            case .unplaceable: return ([], true)
            case .elsewhere: return ([], false)
            }
        }
        let relative: String
        switch target {
        case .note(let path): relative = path + ".md"
        case .file(let path): relative = path
        case .folder(let path):
            if path.isEmpty { return ([], true) }
            relative = path
        default: return ([], false)
        }
        var paths = [relative]
        // A symbolic link inside the vault: the note is also the one it leads to (that is the one that gets locked).
        let real = visibility.root.standardizedFileURL.appendingPathComponent(relative).resolvingSymlinksInPath()
        let base = VaultPath.components(visibility.resolvedRoot.path)
        let parts = VaultPath.components(real.path)
        if parts.count > base.count, zip(parts, base).allSatisfy({ VaultPath.folded($0) == VaultPath.folded($1) }) {
            let realRelative = parts.dropFirst(base.count).joined(separator: "/")
            if VaultPath.folded(realRelative) != VaultPath.folded(relative) { paths.append(realRelative) }
        }
        return (paths, false)
    }

    private enum OutsidePath {
        case placed(AgentStep.Target)
        case unplaceable
        case elsewhere
    }

    /// An absolute path the steps place outside the vault: through a symbolic link, or by the identity of a folder it
    /// lies in (a firmlink, a bind), it may still be in the vault.
    private static func outsidePath(_ raw: String, visibility: AgentStepVisibility) -> OutsidePath {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? String(path.dropFirst(7)) }
        if path.hasPrefix("~"), path != "~", !path.hasPrefix("~/") { return .unplaceable }
        if path == "~" || path.hasPrefix("~/") { path = NSHomeDirectory() + path.dropFirst() }
        guard path.hasPrefix("/") else { return .unplaceable }
        let url = URL(fileURLWithPath: path)
        let real = url.resolvingSymlinksInPath().path
        if real != path {
            let target = AgentStepDescriber.target(path: real, folder: false, visibility)
            if target != .outsideVault { return .placed(target) }
        }
        if let remainder = relativeByIdentity(url, root: visibility.resolvedRoot) {
            let target = AgentStepDescriber.target(path: remainder, folder: false, visibility)
            if target != .outsideVault { return .placed(target) }
        }
        return FileManager.default.fileExists(atPath: url.path) ? .elsewhere : .unplaceable
    }

    /// The path below the vault of `url` when a folder it lies in (or it itself) is the folder of the vault, found by
    /// the identity of the files (not by the spelling of the path).
    private static func relativeByIdentity(_ url: URL, root: URL) -> String? {
        func identity(_ url: URL) -> (any NSObjectProtocol)? {
            (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier
        }
        guard let rootIdentity = identity(root) else { return nil }
        var current = url
        var tail: [String] = []
        while current.path != "/", !current.path.isEmpty {
            let isRoot =
                FileManager.default.fileExists(atPath: current.path) && identity(current)?.isEqual(rootIdentity) == true
            if isRoot { return tail.reversed().joined(separator: "/") }
            tail.append(current.lastPathComponent)
            current = current.deletingLastPathComponent()
        }
        return nil
    }

    /// What a call of an ACP agent put into the conversation: the notes it names, and whether it may have read others.
    /// A step that touched something the agent may not see read nothing there, but it may have read other things that it
    /// names badly (a search over several folders), so it counts as open ended.
    private func namedEvidence(of card: AgentToolCard, input: JSONValue?, step: AgentStep) -> (
        named: [String], unknown: Bool
    ) {
        let result = namedEvidence(ofVisible: card, input: input)
        // Names only, and a note that is recorded when its proposal is applied, read nothing of those that are protected.
        let tool = AgentStepDescriber.note62Tool([card.name, card.title])
        let namesOnly = tool == "list_notes" || tool == "list_tags" || tool == "create_note"
        return (result.named, result.unknown || (step.isProtected && !namesOnly))
    }

    private func namedEvidence(ofVisible card: AgentToolCard, input: JSONValue?) -> (named: [String], unknown: Bool) {
        let visibility = stepVisibility()
        var named: [String] = []
        var unrecognized = false
        func add(_ raw: String) {
            let resolved = Self.evidencePath(raw, visibility: visibility)
            named.append(contentsOf: resolved.paths)
            if resolved.unrecognized { unrecognized = true }
        }
        card.locations.forEach(add)
        // The path the agent named in the arguments, when the update has no locations.
        var givenPaths = card.locations
        for key in ["path", "file_path", "filePath", "notebook_path"] {
            guard let value = input?[key]?.stringValue, !value.isEmpty else { continue }
            givenPaths.append(value)
            if card.locations.isEmpty { add(value) }
        }
        named.removeAll { $0.isEmpty }
        if let tool = AgentStepDescriber.note62Tool([card.name, card.title]) {
            switch tool {
            case "read_note", "propose_edit", "get_backlinks", "get_habit":
                return (named, named.isEmpty || unrecognized)
            case "list_notes", "list_tags":
                // Names only.
                return (named, false)
            case "create_note":
                // A note that does not exist yet: it is recorded when the proposal is applied.
                return ([], false)
            case "delete_note", "delete_file", "log_habit", "unlog_habit":
                // Nothing is read: the same as a delete of an ACP agent.
                return (named, unrecognized)
            default:
                return (named, true)
            }
        }
        switch card.kind {
        case .fetch, .think: return ([], false)
        case .delete, .move: return (named, unrecognized)
        case .search, .execute: return (named, true)
        case .read, .edit, .other: return (named, givenPaths.isEmpty || unrecognized)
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

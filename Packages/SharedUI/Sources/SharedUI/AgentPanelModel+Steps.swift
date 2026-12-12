import AgentKit
import Foundation
import VaultKit

extension AgentPanelModel {
    /// The command of a shell call, the arguments of a tool of Note62, or the words of the agent for the other calls
    /// that have no file to name (the detail of the line).
    static func inputDetail(of card: AgentToolCard, root: URL) -> String? {
        if let tool = AgentStepDescriber.note62Tool([card.name, card.title]) {
            return AgentSteps.inputText(tool: tool, input: card.rawInput)
        }
        switch card.kind {
        case .execute:
            guard let command = AgentStepDescriber.commandString(card.rawInput) else { return nil }
            return AgentStepText.shortened(display(command, root: root), limit: 400)
        case .search, .fetch, .other:
            return card.title.isEmpty ? nil : AgentStepText.shortened(card.title, limit: 200)
        case .read, .edit, .delete, .move, .think:
            return nil
        }
    }

    /// What the agent may see: the vault, the locked notes and folders, and the folders excluded from agents.
    func stepVisibility() -> AgentStepVisibility {
        let access = AgentNoteAccess(
            vault: vault,
            excludedFolders: acp.run?.excludedFolders ?? built?.excludedFolders ?? effective.excludedFolders)
        let protected = protectedPaths()
        let lockedNotes = Set(
            protected.filter { !$0.hasPrefix("folder:") }.map {
                VaultPath.folded($0.replacingOccurrences(of: Vault.lockedSuffix, with: ""))
            })
        let lockedFolders = protected.filter { $0.hasPrefix("folder:") }.map {
            VaultPath.components(String($0.dropFirst(7))).map(VaultPath.folded)
        }
        return AgentStepVisibility(root: vault.rootURL) { path in
            if access.isHidden(path) { return true }
            let folded = VaultPath.folded(path)
            if lockedNotes.contains(folded) { return true }
            let parts = VaultPath.components(path).map(VaultPath.folded)
            return lockedFolders.contains { $0.count <= parts.count && zip($0, parts).allSatisfy { $0 == $1 } }
        }
    }

    /// The calls that did not report back when the turn ended (cancelled, failed, ended) are interrupted: no spinner, and
    /// they are not paired with a call of a later round.
    func interruptUnfinishedSteps() {
        for index in entries.indices {
            switch entries[index].kind {
            case .tool(_, false, _) where !entries[index].isInterrupted:
                entries[index].isInterrupted = true
            case .toolCall(var card) where card.status == .pending || card.status == .running:
                card.status = .interrupted
                entries[index].kind = .toolCall(card)
            default:
                break
            }
        }
    }

    /// The item of a line for an entry, kept while the entry does not change (the panel draws the lines again with
    /// every piece of the answer that streams in).
    func stepItem(for entry: AgentChatEntry) -> AgentStepItem? {
        if let cached = stepItemCache[entry.id], cached.entry == entry { return cached.item }
        let item = AgentSteps.stepItem(entry)
        stepItemCache[entry.id] = (entry, item)
        return item
    }

    /// The lines of the conversation (or of a part of it) as the panel draws them.
    public func stepLines(_ entries: [AgentChatEntry]) -> [AgentStepLine] {
        AgentSteps.lines(entries) { stepItem(for: $0) }
    }

    /// The oldest call of this turn that has not finished (a cancelled turn leaves its calls unfinished).
    func firstUnfinishedTool(_ name: String, withoutStep: Bool) -> Int? {
        let start = entries.lastIndex { if case .user = $0.kind { true } else { false } } ?? 0
        return entries.indices.dropFirst(start).first { index in
            guard case .tool(let toolName, false, _) = entries[index].kind, toolName == name,
                !entries[index].isInterrupted
            else { return false }
            return !withoutStep || entries[index].step == nil
        }
    }

    /// A short text of the result, or the file a diff is about.
    static func detail(of content: [ACPToolContent], root: URL) -> String? {
        for item in content {
            switch item {
            case .text(let text):
                let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !line.isEmpty { return display(String(line.prefix(400)), root: root) }
            case .diff(let path, _, _):
                return relativePath(path, root: root) ?? display(path, root: root)
            case .terminal, .other:
                continue
            }
        }
        return nil
    }

    /// The arguments of a call of the direct API arrived: the line says what the call does. The calls of a round run
    /// one after the other, so the first one without arguments is this one.
    func noteToolInput(name: String, input: JSONValue) {
        guard let index = firstUnfinishedTool(name, withoutStep: true) else { return }
        let step = AgentStepDescriber.describe(note62: name, input: input, visibility: stepVisibility())
        entries[index].step = step
        entries[index].stepInput = step.showsInput ? AgentSteps.inputText(tool: name, input: input) : nil
    }
}

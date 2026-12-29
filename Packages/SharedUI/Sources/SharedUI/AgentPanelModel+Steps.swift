import AgentKit
import Foundation
import VaultKit

/// What the lines of the steps keep between two drawings: the item of each entry while the entry does not change, and
/// the visibility while the excluded folders and the protected notes do not.
struct StepCache {
    struct Key: Equatable {
        var root: String
        var excluded: [String]
        var protected: Set<String>
    }

    var items: [Int: (entry: AgentChatEntry, item: AgentStepItem?)] = [:]
    var visibility: (key: Key, value: AgentStepVisibility)?
}

extension AgentPanelModel {
    /// What the step is in words, and what its detail may show. A step that touches what the agent may not see keeps
    /// no detail: the line only says so. What a step may show only ever narrows during its life.
    func refreshedStep(
        of card: AgentToolCard, known: AgentStep?, wasUnsafe: Bool, visibility: AgentStepVisibility
    ) -> AgentStep {
        var step: AgentStep
        if wasUnsafe, let known {
            step = known
        } else {
            step = AgentStepDescriber.describe(
                AgentStepCall(
                    kind: card.kind, name: card.name, title: card.title, paths: card.locations, input: card.rawInput,
                    unsafeInput: card.rawUnsafe),
                visibility: visibility)
        }
        if let known {
            if known.isProtected { step = known }
            step.showsInput = step.showsInput && known.showsInput
            step.showsOutput = step.showsOutput && known.showsOutput
        }
        if card.rawUnsafe {
            step.showsInput = false
            step.showsOutput = false
        }
        return step
    }

    /// A late update that says the call is still going does not bring back a call the turn left interrupted.
    static func status(after update: ACPToolStatus?, current: AgentToolCard.Status) -> AgentToolCard.Status {
        switch update {
        case .completed?: return .completed
        case .failed?: return .failed
        case .pending?: return current == .interrupted ? current : .pending
        case .inProgress?: return current == .interrupted ? current : .running
        case .unknown?, nil: return current
        }
    }

    /// What the update says about the end of the call: why it failed (the category only) and the exit code of a command.
    /// An agent may report the error while the call is still "in progress" and then only send `failed` without any
    /// field (the omitted fields are unchanged), so the category of an earlier message is kept until the call fails.
    static func recordOutcome(of call: ACPToolCall, on card: inout AgentToolCard, step: AgentStep) {
        if let code = AgentStepFailure.exitCode(of: call.rawOutput) { card.exitCode = code }
        if let message = AgentStepFailure.message(content: call.content, rawOutput: call.rawOutput) {
            let category = AgentStepFailure.classify(message, step: step)
            // A later message that only says "error" does not take back a more precise earlier one.
            if category != .toolError || card.reportedFailure == nil { card.reportedFailure = category }
        }
        guard card.status == .failed else {
            card.failure = nil
            return
        }
        if step.isProtected {
            card.failure = .declinedByApp
        } else {
            card.failure = card.reportedFailure ?? AgentStepFailure.classify(nil, step: step)
        }
    }

    /// What the agent said about the error of a failed call, for the detail of the line. It is shown (and kept in the
    /// history) only when the call itself is open (`showsInput`: nothing in it touches what the agent may not see) and
    /// the text passes `isSafeErrorText`; otherwise the line says that the detail is hidden. The text is shortened and
    /// the paths in it are relative to the vault. As the category, it may come while the call is still "in progress".
    static func recordError(
        of call: ACPToolCall, on card: inout AgentToolCard, step: AgentStep, visibility: AgentStepVisibility, root: URL
    ) {
        // A text taken from the result while the step could show it is not kept once the step cannot (the call turned
        // into a command or a search): it may be what a command printed.
        if !step.showsOutput, card.reportedErrorFromResult {
            card.reportedError = nil
            card.reportedErrorWithheld = true
            card.reportedErrorFromResult = false
        }
        let found = AgentStepFailure.errorTexts(
            content: call.content, rawOutput: call.rawOutput, includesResult: step.showsOutput)
        if let raw = found.text {
            // The whole text is checked, then shortened (a text over the limit of the check is not safe: it is left out).
            let full = display(raw, root: root)
            if step.showsInput, !card.rawUnsafe, AgentStepDescriber.isSafeErrorText(full, visibility: visibility) {
                card.reportedError = AgentStepText.shortened(full, limit: AgentStepFailure.errorTextLimit)
                card.reportedErrorWithheld = false
                card.reportedErrorFromResult = found.usesResult
            } else {
                card.reportedError = nil
                card.reportedErrorWithheld = true
            }
        }
        guard card.status == .failed else {
            card.errorText = nil
            card.errorWithheld = false
            return
        }
        // What a step may show only ever narrows: a call that turned out to touch something hidden keeps no text.
        if step.showsInput, !card.rawUnsafe {
            card.errorText = card.reportedError
            card.errorWithheld = card.reportedErrorWithheld
        } else {
            card.errorText = nil
            card.errorWithheld = true
        }
    }

    /// The command of a shell call, the arguments of a tool of Note62, or the words of the agent for the other calls
    /// that have no file to name (the detail of the line).
    static func inputDetail(of card: AgentToolCard, root: URL) -> String? {
        if let tool = AgentStepDescriber.note62Tool([card.name, card.title]) {
            return AgentSteps.inputText(tool: tool, input: card.rawInput)
        }
        switch card.kind {
        case .other where card.sentCommand || AgentStepDescriber.commandString(card.rawInput) != nil, .execute:
            guard let command = AgentStepDescriber.commandString(card.rawInput) else {
                // The agent sent no command: what it sent (its title) is shown, not nothing.
                return card.title.isEmpty ? nil : AgentStepText.shortened(card.title, limit: 400)
            }
            return AgentStepText.shortened(display(command, root: root), limit: 400)
        case .search, .fetch, .other:
            return card.title.isEmpty ? nil : AgentStepText.shortened(card.title, limit: 200)
        case .read, .edit, .delete, .move, .think:
            return nil
        }
    }

    /// What the agent may see: the vault, the locked notes and folders, and the folders excluded from agents. Worked out
    /// again only when one of them changes (it looks at the files of the vault).
    func stepVisibility() -> AgentStepVisibility {
        let excluded = acp.run?.excludedFolders ?? built?.excludedFolders ?? effective.excludedFolders
        let protected = cachedProtectedPaths()
        let access = AgentNoteAccess(vault: vault, excludedFolders: excluded)
        let journals = access.closedJournals
        let key = StepCache.Key(
            root: vault.rootURL.path, excluded: excluded + journals, protected: protected)
        if let cached = stepCache.visibility, cached.key == key { return cached.value }
        let lockedNotes = Set(
            protected.filter { !$0.hasPrefix("folder:") }.map {
                VaultPath.folded($0.replacingOccurrences(of: Vault.lockedSuffix, with: ""))
            })
        let lockedFolders = protected.filter { $0.hasPrefix("folder:") }.map {
            VaultPath.components(String($0.dropFirst(7))).map(VaultPath.folded)
        }
        let names =
            access.excludedFolders + journals + lockedNotes
            + lockedFolders.map { $0.joined(separator: "/") }
        let value = AgentStepVisibility(
            root: vault.rootURL,
            isHidden: { path in
                if access.isHidden(path) { return true }
                if lockedNotes.contains(VaultPath.folded(path)) { return true }
                let parts = VaultPath.components(path).map(VaultPath.folded)
                return lockedFolders.contains { $0.count <= parts.count && zip($0, parts).allSatisfy { $0 == $1 } }
            },
            isHiddenFolder: { access.isHidden($0, isDirectory: true) }, protectedNames: names)
        stepCache.visibility = (key, value)
        return value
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
        if let cached = stepCache.items[entry.id], cached.entry == entry { return cached.item }
        let item = AgentSteps.stepItem(entry)
        stepCache.items[entry.id] = (entry, item)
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

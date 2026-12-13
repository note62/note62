import AgentKit
import Foundation
import VaultKit

// What an ACP agent may even ask the person for (docs/08, "Zápis mimo Note62"). The agent has tools of its own (a shell,
// an editor of files) that write to the disk without Note62, and the only moment Note62 can stop them is the agent's
// `session/request_permission`. At the levels "Read" and "Drafts" such a request is refused here, before the person
// sees a card: whatever the agent wants to change must go through `fs/write_text_file` (a proposal), where the person
// approves each change. The text of the request is untrusted: the decision looks at what the agent says it does
// (`kind`, the name of the tool, the arguments) and fails closed.

enum ACPPermissionVerdict: Equatable {
    /// Show the card: the person decides.
    case ask
    /// Refuse without asking.
    case deny(ACPPermissionDenial)
}

public enum ACPPermissionDenial: Equatable, Sendable {
    /// The request would write (or may write: a command that is not a plain read, an unknown tool).
    case write
    /// The level lets nothing through.
    case readOnly
    /// A change that Note62 cannot check against the protected places (a name made at run time, a program that runs
    /// what it is given, a path it cannot see), so the person is not asked about it.
    case unverifiable
    /// The request touches something the agent may never change: a locked note, an excluded folder, `.note62/`.
    case protected
}

enum ACPPermissionPolicy {
    /// Keys of the arguments that carry text to write. A call that says it only reads and has one of them is a write.
    private static let writingKeys: Set<String> = [
        "content", "new_string", "new_str", "old_string", "old_str", "new_text", "edits", "patch", "diff",
        "insert_text",
        "file_text", "new_source", "text",
    ]

    static func verdict(
        level: AgentPermissionLevel, request: ACPPermissionRequest, visibility: AgentStepVisibility
    ) -> ACPPermissionVerdict {
        let call = request.toolCall
        let kind = AgentToolCard.Kind(call.kind)
        let unsafe = call.rawInput.map { !AgentStepDescriber.isSafeInput($0, visibility: visibility) } ?? false
        let step = AgentStepDescriber.describe(
            AgentStepCall(
                kind: kind, name: call.name, title: call.title, paths: (call.locations ?? []).map(\.path),
                input: call.rawInput, unsafeInput: unsafe),
            visibility: visibility)
        let isWrite = writes(step: step, call: call)
        // Nothing may touch a protected place, whoever asks and whatever the level: the person is not asked. Reads
        // count too: the agent would read what the person locked or excluded.
        if step.targets.contains(.protected) || namesProtected(call, visibility: visibility) {
            return .deny(.protected)
        }
        switch level {
        case .write:
            // A change whose target cannot be seen (a variable, a glob, a program that runs what it is given, a
            // path outside the vault) cannot be checked against what is protected: refused, with its own reason.
            guard isWrite else { return .ask }
            switch writeCheck(call: call, step: step, visibility: visibility) {
            case .fine: return .ask
            case .protected: return .deny(.protected)
            case .unverifiable: return .deny(.unverifiable)
            }
        case .drafts:
            // Even a "propose_edit" is refused: Note62 does not offer such a tool to ACP agents (they write through
            // `fs/write_text_file`), so a call that says so is the agent's own tool with a borrowed name.
            return isWrite ? .deny(.write) : .ask
        case .read:
            return isWrite ? .deny(.readOnly) : .ask
        }
    }

    /// What is known about the targets of a change at the level that lets the person allow it.
    private static func writeCheck(
        call: ACPToolCall, step: AgentStep, visibility: AgentStepVisibility
    ) -> ACPWriteCheck {
        if let command = AgentStepDescriber.commandString(call.rawInput) {
            return ACPCommandGuard.check(command, visibility: visibility)
        }
        // Leaving a mode names nothing to change, unless the call carries paths or text to write.
        if call.kind == .switchMode, step.targets.isEmpty, !carriesText(call.rawInput) { return .fine }
        // A call with no command: its targets are the paths of the call. Without any, nothing is known.
        var known = false
        for target in step.targets {
            switch target {
            case .note, .file: known = true
            case .folder(let relative):
                known = true
                let folded = VaultPath.components(relative).map(VaultPath.folded).joined(separator: "/")
                let holds = visibility.protectedNames.contains {
                    folded.isEmpty || $0 == folded || $0.hasPrefix(folded + "/")
                }
                if holds, step.action != .listFolder { return .protected }
            case .protected: return .protected
            case .outsideVault: return .unverifiable
            case .query, .program: break
            }
        }
        return known ? .fine : .unverifiable
    }

    /// Whether the call may change something. The `kind` the agent declares is an upper bound: a kind that changes
    /// things is a write whatever the title or the name of the tool says, and a tool name of Note62 does not make a
    /// call of another kind harmless. What is not known to be a plain read of the notes, a search or a thought is a write.
    private static func writes(step: AgentStep, call: ACPToolCall) -> Bool {
        let input = call.rawInput
        switch call.kind {
        case .edit?, .delete?, .move?, .switchMode?:
            return true
        case .execute?:
            // Only a command that is there as text (or a list of words) can be classified; the title is the agent's
            // own words.
            guard AgentStepDescriber.commandString(input) != nil else { return true }
        case .read?, .search?, .think?, .fetch?:
            // A call that says it reads has no command to run.
            if hasCommandKey(input) { return true }
        default:
            // A tool of Note62 is trusted as a read by its qualified (MCP) name only; a bare `read_note` of a tool of
            // another or no kind is the agent's own tool with a borrowed name.
            if hasCommandKey(input) || (isNote62Read(step) && !hasQualifiedNote62Name(call)) { return true }
        }
        switch step.action {
        case .readNote, .listFolder, .searchNotes, .listTasks, .listTags, .backlinks, .think:
            return carriesText(input)
        case .fetch:
            // Reaching the network does not change a note; the person decides about it.
            return carriesText(input)
        case .proposeEdit, .createNote, .editNote, .deleteNote, .moveNote, .runCommand, .other:
            return true
        }
    }

    private static func isNote62Read(_ step: AgentStep) -> Bool {
        switch step.action {
        case .readNote, .searchNotes, .listFolder, .listTasks, .listTags, .backlinks: true
        default: false
        }
    }

    /// The name an MCP client gives a tool of the Note62 server: `mcp__note62__<tool>` or `note62: <tool>`, exactly.
    private static func hasQualifiedNote62Name(_ call: ACPToolCall) -> Bool {
        [call.name, call.title].compactMap { $0?.lowercased() }.contains { text in
            guard let tool = AgentStepDescriber.note62Tool([text]) else { return false }
            return text == "mcp__note62__" + tool || text == "note62: " + tool
        }
    }

    private static let commandKeys: Set<String> = ["command", "cmd"]

    private static func hasCommandKey(_ input: JSONValue?) -> Bool {
        guard let input else { return false }
        switch input {
        case .object(let fields):
            return fields.contains { commandKeys.contains($0.key.lowercased()) || hasCommandKey($0.value) }
        case .array(let items):
            return items.contains(where: hasCommandKey)
        default:
            return false
        }
    }

    /// Whether any text of the call (the words of the agent, the paths, every string of the arguments) names a protected
    /// place in any spelling (`AgentStepDescriber.namesProtected` folds the case and the Unicode form).
    private static func namesProtected(_ call: ACPToolCall, visibility: AgentStepVisibility) -> Bool {
        var texts = [call.title, call.name].compactMap { $0 } + (call.locations ?? []).map(\.path)
        func collect(_ value: JSONValue, depth: Int) {
            guard depth < 8 else { return }
            switch value {
            case .string(let text): texts.append(text)
            case .array(let items): items.forEach { collect($0, depth: depth + 1) }
            case .object(let fields):
                for (key, nested) in fields {
                    texts.append(key)
                    collect(nested, depth: depth + 1)
                }
            default: break
            }
        }
        if let input = call.rawInput { collect(input, depth: 0) }
        return texts.contains { mentions($0, visibility: visibility) }
    }

    /// Whether a text names a protected place as a whole name (a word or a part of a path), in any spelling: the case
    /// and the Unicode form are folded and the quotes taken out. A word that only contains the name of a folder
    /// (`Archivuj` and the folder `Archiv`) does not.
    static func mentions(_ text: String, visibility: AgentStepVisibility) -> Bool {
        let plain = VaultPath.folded(text.filter { !"\"'\\".contains($0) })
        func isWordCharacter(_ character: Character) -> Bool { character.isLetter || character.isNumber }
        for name in visibility.protectedNames where !name.isEmpty {
            var start = plain.startIndex
            while let range = plain.range(of: name, range: start..<plain.endIndex) {
                let before = range.lowerBound > plain.startIndex ? plain[plain.index(before: range.lowerBound)] : nil
                let after = range.upperBound < plain.endIndex ? plain[range.upperBound] : nil
                if !(before.map(isWordCharacter) ?? false), !(after.map(isWordCharacter) ?? false) { return true }
                start = plain.index(after: range.lowerBound)
            }
        }
        return false
    }

    private static func carriesText(_ input: JSONValue?) -> Bool {
        guard let input else { return false }
        switch input {
        case .object(let fields):
            return fields.contains { writingKeys.contains($0.key.lowercased()) || carriesText($0.value) }
        case .array(let items):
            return items.contains(where: carriesText)
        default:
            return false
        }
    }
}

/// Answers the permission requests of an ACP agent by the permission level and passes the rest to the person. A
/// refused request is answered with the agent's own "reject" option (so it can go on and use `fs/write_text_file`)
/// and reported to the panel.
final class ACPLevelPermissionHandler: ACPPermissionHandler, @unchecked Sendable {
    private let inner: any ACPPermissionHandler
    private let level: AgentPermissionLevel
    private let visibility: @Sendable () async -> AgentStepVisibility?
    private let denied: @Sendable (ACPPermissionDenial) async -> Void

    init(
        inner: any ACPPermissionHandler, level: AgentPermissionLevel,
        visibility: @escaping @Sendable () async -> AgentStepVisibility?,
        denied: @escaping @Sendable (ACPPermissionDenial) async -> Void
    ) {
        self.inner = inner
        self.level = level
        self.visibility = visibility
        self.denied = denied
    }

    func decide(_ request: ACPPermissionRequest) async -> ACPPermissionDecision {
        // Without a view of what is protected the request cannot be judged: it is refused.
        guard let seen = await visibility() else {
            await denied(.write)
            return Self.rejection(of: request)
        }
        switch ACPPermissionPolicy.verdict(level: level, request: request, visibility: seen) {
        case .ask:
            // There is no "always" at any level: it would give the agent a standing permission (a rule of its own for
            // `rm`, say), and what it then runs never comes back here to be looked at.
            return await inner.decide(Self.withoutStandingAnswers(request))
        case .deny(let reason):
            await denied(reason)
            return Self.rejection(of: request)
        }
    }

    static func withoutStandingAnswers(_ request: ACPPermissionRequest) -> ACPPermissionRequest {
        var copy = request
        copy.options.removeAll { $0.kind == .allowAlways }
        return copy
    }

    /// The option that says no, once; `.cancelled` when the agent offered none (never an "always" option: it would
    /// make the refusal stick in the agent's own settings).
    static func rejection(of request: ACPPermissionRequest) -> ACPPermissionDecision {
        if let option = request.options.first(where: { $0.kind == .rejectOnce }) {
            return .selected(optionID: option.id)
        }
        return .cancelled
    }
}

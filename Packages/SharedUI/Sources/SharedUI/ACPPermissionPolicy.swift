import AgentKit
import Foundation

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
            // A change whose target cannot be seen (a variable, a glob, a `cd` into a variable, a path outside the
            // vault, a command too long to be read) cannot be checked against what is protected: refused.
            return isWrite && isOpaque(step) ? .deny(.protected) : .ask
        case .drafts:
            // Even a "propose_edit" is refused: Note62 does not offer such a tool to ACP agents (they write through
            // `fs/write_text_file`), so a call that says so is the agent's own tool with a borrowed name.
            return isWrite ? .deny(.write) : .ask
        case .read:
            return isWrite ? .deny(.readOnly) : .ask
        }
    }

    /// Whether the step hides what it works on. A change of a note or file named plainly is not hidden even when its
    /// text is too long to be shown; a command or an unknown tool is hidden unless all of it could be read.
    private static func isOpaque(_ step: AgentStep) -> Bool {
        if step.showsInput { return false }
        switch step.action {
        case .editNote, .createNote, .deleteNote, .moveNote, .proposeEdit:
            let plain =
                !step.targets.isEmpty
                && step.targets.allSatisfy {
                    switch $0 {
                    case .note, .file: true
                    default: false
                    }
                }
            return !plain
        default:
            return true
        }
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
            // Only a command that is there as text can be classified; the title is the agent's own words.
            guard commandText(input) != nil else { return true }
        case .read?, .search?, .think?, .fetch?:
            // A call that says it reads has no command to run.
            if hasCommandKey(input) { return true }
        default:
            break
        }
        switch step.action {
        case .readNote, .listFolder, .searchNotes, .listTasks, .listTags, .backlinks, .think, .fetch:
            return carriesText(input)
        case .proposeEdit, .createNote, .editNote, .deleteNote, .moveNote, .runCommand, .other:
            return true
        }
    }

    private static let commandKeys: Set<String> = ["command", "cmd"]

    /// The command of a call, only when it is plain text.
    private static func commandText(_ input: JSONValue?) -> String? {
        guard let fields = input?.objectValue else { return nil }
        for key in fields.keys where commandKeys.contains(key.lowercased()) {
            if let text = fields[key]?.stringValue, !text.isEmpty { return text }
        }
        return nil
    }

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
        return texts.contains { AgentStepDescriber.namesProtected($0, visibility: visibility) }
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
            // Below the level of writing there is no "always": the person would give the agent a standing permission
            // that the level does not allow, and the agent keeps it in its own settings.
            guard level == .write else { return await inner.decide(Self.withoutStandingAnswers(request)) }
            return await inner.decide(request)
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

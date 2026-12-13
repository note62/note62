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
        let isWrite = writes(step: step, input: call.rawInput)
        // Nothing may write to a protected place, whoever asks and whatever the level: the person is not asked.
        if isWrite, step.targets.contains(.protected) || namesProtected(call, visibility: visibility) {
            return .deny(.protected)
        }
        switch level {
        case .write:
            return .ask
        case .drafts:
            // Even a "propose_edit" is refused: Note62 does not offer such a tool to ACP agents (they write through
            // `fs/write_text_file`), so a call that says so is the agent's own tool with a borrowed name.
            return isWrite ? .deny(.write) : .ask
        case .read:
            return isWrite ? .deny(.readOnly) : .ask
        }
    }

    /// Whether the call may change something: everything that is not known to be a plain read of the notes, a search or
    /// a thought, and a "read" that carries text to write.
    private static func writes(step: AgentStep, input: JSONValue?) -> Bool {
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
            return await inner.decide(request)
        case .deny(let reason):
            await denied(reason)
            return Self.rejection(of: request)
        }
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

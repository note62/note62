import AgentKit
import Foundation

// The words and the rows of the steps of the agent (docs/08, docs/09). The texts are looked up in the string catalog
// of the app (`String(localized:)`), with plural forms for "Read 4 notes".

/// `interrupted`: the turn ended (cancelled, failed) before the call reported back.
public enum AgentStepState: Equatable, Sendable { case running, done, failed, interrupted }

public enum AgentStepText {
    /// The line of a step: "Reading note “Journal/2026-12-12”", "Read note …", "Reading note … – failed". `count` is
    /// the number of things merged into the line (more than one gives "Read 4 notes").
    public static func title(
        _ step: AgentStep, state: AgentStepState, count: Int? = nil, generic: Bool? = nil,
        failure: AgentStepFailure? = nil
    ) -> String {
        // A step that failed or was interrupted is worded as the attempt ("Reading … – failed").
        let running = state != .done
        let total = count ?? step.count
        let line =
            total > 1
            ? merged(step.action, count: total, running: running, generic: generic ?? !step.isAllOfOneKind)
            : single(step, running: running)
        guard total <= 1 else { return line }
        switch state {
        case .failed:
            switch failure {
            case .declinedByApp?: return String(localized: "\(line) – declined by the app")
            case .notFound?: return String(localized: "\(line) – not found")
            case .toolError?: return String(localized: "\(line) – error of the agent's tool")
            case nil: return String(localized: "\(line) – failed")
            }
        case .interrupted: return String(localized: "\(line) – interrupted")
        case .running, .done: return line
        }
    }

    private static func merged(_ action: AgentStep.Action, count: Int, running: Bool, generic: Bool) -> String {
        switch (action, running) {
        case (.readNote, true) where generic: String(localized: "Reading \(count) items")
        case (.readNote, false) where generic: String(localized: "Read \(count) items")
        case (.listFolder, true) where generic: String(localized: "Browsing \(count) items")
        case (.listFolder, false) where generic: String(localized: "Browsed \(count) items")
        case (.readNote, true): String(localized: "Reading \(count) notes")
        case (.readNote, false): String(localized: "Read \(count) notes")
        case (.listFolder, true): String(localized: "Browsing \(count) folders")
        case (.listFolder, false): String(localized: "Browsed \(count) folders")
        case (.searchNotes, true): String(localized: "Running \(count) searches")
        case (.searchNotes, false): String(localized: "Ran \(count) searches")
        case (.runCommand, true): String(localized: "Running \(count) commands")
        case (.runCommand, false): String(localized: "Ran \(count) commands")
        default: single(AgentStep(action), running: running)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity
    private static func single(_ step: AgentStep, running: Bool) -> String {
        let target = step.targets.first
        switch step.action {
        case .readNote:
            let object = object(target)
            return running ? String(localized: "Reading \(object)") : String(localized: "Read \(object)")
        case .listFolder:
            let object = object(target)
            return running ? String(localized: "Browsing \(object)") : String(localized: "Browsed \(object)")
        case .backlinks:
            let object = object(target)
            return running
                ? String(localized: "Looking up links to \(object)") : String(localized: "Looked up links to \(object)")
        case .proposeEdit:
            let object = genitive(target)
            return running
                ? String(localized: "Proposing a change \(object)") : String(localized: "Proposed a change \(object)")
        case .editNote:
            let object = object(target)
            return running ? String(localized: "Editing \(object)") : String(localized: "Edited \(object)")
        case .createNote:
            let object = object(target)
            return running ? String(localized: "Creating \(object)") : String(localized: "Prepared \(object)")
        case .deleteNote:
            let object = object(target)
            return running ? String(localized: "Deleting \(object)") : String(localized: "Deleted \(object)")
        case .moveNote:
            let object = object(target)
            return running ? String(localized: "Moving \(object)") : String(localized: "Moved \(object)")
        case .searchNotes:
            // The agent looked somewhere else than in the notes (its own files): it must not say "the notes".
            if step.targets.contains(.outsideVault) {
                if case .query(let text)? = target {
                    let query = shortened(text, limit: 60)
                    return running
                        ? String(localized: "Searching for “\(query)” outside the vault")
                        : String(localized: "Searched for “\(query)” outside the vault")
                }
                return running
                    ? String(localized: "Searching outside the vault") : String(localized: "Searched outside the vault")
            }
            if case .query(let text)? = target {
                let query = shortened(text, limit: 60)
                return running
                    ? String(localized: "Searching for “\(query)”") : String(localized: "Searched for “\(query)”")
            }
            return running ? String(localized: "Searching the notes") : String(localized: "Searched the notes")
        case .listTasks:
            return running ? String(localized: "Loading tasks") : String(localized: "Loaded tasks")
        case .listTags:
            return running ? String(localized: "Loading tags") : String(localized: "Loaded tags")
        case .listHabits:
            return running ? String(localized: "Loading habits") : String(localized: "Loaded habits")
        case .readHabit:
            let object = habit(target)
            return running ? String(localized: "Reading \(object)") : String(localized: "Read \(object)")
        case .logHabit, .unlogHabit:
            return habitChange(step, running: running)
        case .runCommand:
            if case .program(let name)? = target {
                return running ? String(localized: "Running command \(name)") : String(localized: "Ran command \(name)")
            }
            return running ? String(localized: "Running a command") : String(localized: "Ran a command")
        case .fetch:
            return running ? String(localized: "Loading a web page") : String(localized: "Loaded a web page")
        case .think:
            return running ? String(localized: "Thinking") : String(localized: "Thought")
        case .other:
            return running ? String(localized: "Using a tool") : String(localized: "Used a tool")
        }
    }

    private static func habitChange(_ step: AgentStep, running: Bool) -> String {
        let object = habit(step.targets.first)
        switch (step.action == .logHabit, step.day, running) {
        case (true, let day?, true): return String(localized: "Checking off \(object) for \(day)")
        case (true, let day?, false): return String(localized: "Checked off \(object) for \(day)")
        case (true, nil, true): return String(localized: "Checking off \(object) for today")
        case (true, nil, false): return String(localized: "Checked off \(object) for today")
        case (false, let day?, true): return String(localized: "Unchecking \(object) for \(day)")
        case (false, let day?, false): return String(localized: "Unchecked \(object) for \(day)")
        case (false, nil, true): return String(localized: "Unchecking \(object) for today")
        case (false, nil, false): return String(localized: "Unchecked \(object) for today")
        }
    }

    /// A habit is a note: it is named as a habit, anything else (a protected item) as for the other steps.
    private static func habit(_ target: AgentStep.Target?) -> String {
        switch target {
        case .note(let path)?: String(localized: "habit “\(shortened(path, limit: 52, keepEnd: true))”")
        case nil: String(localized: "a habit")
        default: object(target)
        }
    }

    /// What the step is about, as the object of the verb (accusative in Czech).
    static func object(_ target: AgentStep.Target?) -> String {
        switch target {
        case .note(let path)?: String(localized: "note “\(shortened(path, limit: 52, keepEnd: true))”")
        case .file(let path)?: String(localized: "file “\(shortened(path, limit: 52, keepEnd: true))”")
        case .folder(let path)?:
            if path.isEmpty {
                String(localized: "the vault")
            } else {
                String(localized: "folder “\(shortened(path, limit: 52, keepEnd: true))”")
            }
        case .outsideVault?: String(localized: "a file outside the vault")
        case .protected?: String(localized: "a protected item")
        case .query?, .program?, nil: String(localized: "a note")
        }
    }

    /// The same as the genitive ("a change of note …").
    static func genitive(_ target: AgentStep.Target?) -> String {
        switch target {
        case .note(let path)?: String(localized: "of note “\(shortened(path, limit: 52, keepEnd: true))”")
        case .file(let path)?: String(localized: "of file “\(shortened(path, limit: 52, keepEnd: true))”")
        case .outsideVault?: String(localized: "of a file outside the vault")
        case .protected?: String(localized: "of a protected item")
        case .folder?, .query?, .program?, nil: String(localized: "of a note")
        }
    }

    /// A text of at most `limit` characters; a path keeps its end (the name of the note), other text its beginning.
    static func shortened(_ text: String, limit: Int, keepEnd: Bool = false) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        guard flat.count > limit else { return flat }
        return keepEnd ? "…" + flat.suffix(limit - 1) : flat.prefix(limit - 1) + "…"
    }
}

/// Why the detail of a failed call has no text of the error.
public enum AgentStepNote: Equatable, Sendable {
    /// The call or the text of the error could name what the agent may not see.
    case hidden
    /// The agent sent no reason of the failure (and no command, when it is a command that has none).
    case nothingSent
}

/// One tool call of the agent in the list of steps.
public struct AgentStepItem: Identifiable, Equatable, Sendable {
    public let id: Int
    public var step: AgentStep
    public var state: AgentStepState
    /// The command or the arguments, shortened (the detail of the line).
    public var input: String?
    /// The start of the result, shortened (the detail of the line).
    public var output: String?

    /// Why the call failed, when it is known.
    public var failure: AgentStepFailure?
    /// What the agent said about the error, shortened (only of a failed call, and only when it may be shown).
    public var errorText: String?
    /// What to say in the detail of a failed call that has no text of the error.
    public var note: AgentStepNote?
    /// The agent sent a command (the detail may show only its title or nothing).
    public var sentCommand: Bool

    public let title: String

    public init(
        id: Int, step: AgentStep, state: AgentStepState, input: String?, output: String?,
        failure: AgentStepFailure? = nil, errorText: String? = nil, note: AgentStepNote? = nil,
        sentCommand: Bool = true
    ) {
        self.sentCommand = sentCommand
        self.id = id
        self.step = step
        self.state = state
        self.input = input
        self.output = output
        self.failure = failure
        self.errorText = errorText
        self.note = note
        title = AgentStepText.title(step, state: state, failure: failure)
    }

    /// The sentence for `note`.
    public var noteText: String? {
        switch note {
        case .hidden?:
            return String(localized: "The details are hidden: they could hold what the agent may not see.")
        case .nothingSent?:
            if step.action == .runCommand && !sentCommand {
                return String(localized: "The agent sent neither the command nor the reason for the error.")
            }
            return String(localized: "The agent did not say why the call failed.")
        case nil:
            return nil
        }
    }

    /// What the call touched, one text per thing (shown when the call touched more than one).
    public var objects: [String] {
        // Only what was read or listed: the query of a search is not a note.
        guard step.action == .readNote || step.action == .listFolder, step.targets.count > 1 else { return [] }
        return step.targets.map { AgentStepText.object($0) }
    }
}

/// A line of the panel: one tool call, or consecutive calls of the same kind ("Read 4 notes").
public struct AgentStepRow: Identifiable, Equatable, Sendable {
    public let id: Int
    public private(set) var items: [AgentStepItem]
    public private(set) var title = ""

    public init(id: Int, items: [AgentStepItem]) {
        self.id = id
        self.items = items
        title = makeTitle()
    }

    mutating func append(_ item: AgentStepItem) {
        items.append(item)
        title = makeTitle()
    }

    public var action: AgentStep.Action { items[0].step.action }

    public var state: AgentStepState {
        if items.contains(where: { $0.state == .running }) { return .running }
        if items.contains(where: { $0.state == .failed }) { return .failed }
        return items.contains(where: { $0.state == .interrupted }) ? .interrupted : .done
    }

    /// How many calls of the line failed or were interrupted.
    public var failedCount: Int { items.filter { $0.state == .failed || $0.state == .interrupted }.count }

    /// How many things the line stands for.
    public var count: Int { items.reduce(0) { $0 + $1.step.count } }

    private func makeTitle() -> String {
        if items.count == 1 { return items[0].title }
        // A merged line says "Read 4 notes" (or "items" when some are not notes); the failed ones are told apart in
        // the detail.
        let state: AgentStepState = self.state == .running ? .running : .done
        let generic = !items.allSatisfy { $0.step.isAllOfOneKind }
        return AgentStepText.title(items[0].step, state: state, count: count, generic: generic)
    }

    /// There is something to show when the line is opened.
    public var hasDetail: Bool {
        items.count > 1
            || items.contains {
                $0.input != nil || $0.output != nil || $0.errorText != nil || $0.note != nil || !$0.objects.isEmpty
            }
    }
}

/// The conversation as the panel draws it: the tool calls of a run become lines, the rest stays as it is.
public enum AgentStepLine: Identifiable, Equatable, Sendable {
    case steps(AgentStepRow)
    case entry(AgentChatEntry)

    public var id: Int {
        switch self {
        case .steps(let row): row.id
        case .entry(let entry): entry.id
        }
    }
}

public enum AgentSteps {
    /// Consecutive tool calls of the same kind (reads, listings, searches, commands) are one line.
    public static func lines(
        _ entries: [AgentChatEntry], item makeItem: (AgentChatEntry) -> AgentStepItem?
    ) -> [AgentStepLine] {
        var result: [AgentStepLine] = []
        for entry in entries {
            guard let item = makeItem(entry) else {
                result.append(.entry(entry))
                continue
            }
            if case .steps(var row)? = result.last, row.action == item.step.action, item.step.action.isMergeable {
                row.append(item)
                result[result.count - 1] = .steps(row)
            } else {
                result.append(.steps(AgentStepRow(id: entry.id, items: [item])))
            }
        }
        return result
    }

    /// "Exit code 1": the short result of a command (its output is never shown, it may list names the agent may not see).
    static func exitCodeText(_ code: Int) -> String { String(localized: "Exit code \(code)") }

    public static func lines(_ entries: [AgentChatEntry]) -> [AgentStepLine] {
        lines(entries, item: stepItem)
    }

    static func stepItem(_ entry: AgentChatEntry) -> AgentStepItem? {
        switch entry.kind {
        case .tool(let name, let isFinished, let isError):
            let step = entry.step ?? AgentStep(directAction(name))
            let state: AgentStepState =
                isError ? .failed : isFinished ? .done : entry.isInterrupted ? .interrupted : .running
            return AgentStepItem(
                id: entry.id, step: step, state: state, input: step.showsInput ? entry.stepInput : nil, output: nil)
        case .toolCall(let card):
            let step = card.step ?? AgentStep(.other)
            let state: AgentStepState =
                switch card.status {
                case .pending, .running: .running
                case .completed: .done
                case .failed: .failed
                case .interrupted: .interrupted
                }
            var output = step.showsOutput ? card.detail : nil
            // A command (also one recognised as a read or a search) shows how it ended, never what it printed.
            if !step.showsOutput, card.isShellCall, let code = card.exitCode { output = exitCodeText(code) }
            var note: AgentStepNote?
            let errorText = state == .failed && step.showsInput ? card.errorText : nil
            if state == .failed, errorText == nil {
                if card.errorWithheld || !step.showsInput {
                    note = .hidden
                } else if card.isErrorRecorded {
                    note = .nothingSent
                }
            }
            return AgentStepItem(
                id: entry.id, step: step, state: state, input: step.showsInput ? card.input : nil, output: output,
                failure: state == .failed ? card.failure : nil, errorText: errorText, note: note,
                sentCommand: card.sentCommand)
        default:
            return nil
        }
    }

    /// The action of a tool of Note62 before its arguments are known.
    static func directAction(_ name: String) -> AgentStep.Action {
        switch name {
        case "read_note", "get_outline": .readNote
        case "write_note", "insert_into_note", "set_properties": .editNote
        case "search_notes": .searchNotes
        case "list_notes": .listFolder
        case "get_backlinks": .backlinks
        case "list_tasks": .listTasks
        case "list_tags": .listTags
        case "list_habits": .listHabits
        case "get_habit": .readHabit
        case "log_habit": .logHabit
        case "unlog_habit": .unlogHabit
        case "propose_edit": .proposeEdit
        case "create_note": .createNote
        case "delete_note", "delete_file": .deleteNote
        default: .other
        }
    }

    // MARK: Detail

    /// The arguments of a tool of Note62 as `path: Plan.md`: only the short ones that say what the call is about, never
    /// the text of a note (`old_text`, `new_text`, `content`).
    static func inputText(tool: String, input: JSONValue?) -> String? {
        var lines = [tool]
        for key in ["path", "query", "folder", "tag", "heading", "view", "date"] {
            if let value = input?[key]?.stringValue, !value.isEmpty {
                lines.append("\(key): \(AgentStepText.shortened(value, limit: 200))")
            }
        }
        return lines.joined(separator: "\n")
    }
}

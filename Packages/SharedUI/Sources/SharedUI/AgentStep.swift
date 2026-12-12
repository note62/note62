import AgentKit
import Foundation
import VaultKit

// What the agent is doing, in the words of a person (docs/08, docs/09): the panel shows "Reading note Journal/…" and
// not `cat "…"` with the whole output. This file is the meaning of a tool call; the wording is in `AgentStepText`.
// A step never carries the content of a note: only the name the agent gave, and only when the agent may see it.

/// One step of the agent as the panel describes it.
public struct AgentStep: Equatable, Sendable {
    public enum Action: Equatable, Sendable {
        case readNote, listFolder, searchNotes, listTasks, listTags, backlinks
        case proposeEdit, editNote, createNote, deleteNote, moveNote
        case runCommand, fetch, think, other

        /// Consecutive steps of these kinds are shown as one line ("Read 4 notes").
        var isMergeable: Bool {
            switch self {
            case .readNote, .listFolder, .searchNotes, .runCommand: true
            default: false
            }
        }
    }

    public enum Target: Equatable, Sendable {
        /// A Markdown note: the vault-relative path without `.md`.
        case note(String)
        /// A folder of the vault (`""` is the vault itself).
        case folder(String)
        /// Another file of the vault.
        case file(String)
        case query(String)
        /// The name of the program of a shell command (without the arguments).
        case program(String)
        /// A path outside the vault: the name is not shown.
        case outsideVault
        /// A locked or excluded note or folder, or an internal one: the agent may not see it, so its name is not shown.
        case protected
    }

    public var action: Action
    public var targets: [Target]
    /// The command or the arguments may be shown in the detail: nothing in them is protected or outside the vault.
    /// Closed by default.
    public var showsInput = false
    /// The result may be shown in the detail. Closed by default.
    public var showsOutput = false

    /// Two steps are the same when they say the same; what the detail may show is not part of it.
    public static func == (lhs: AgentStep, rhs: AgentStep) -> Bool {
        lhs.action == rhs.action && lhs.targets == rhs.targets
    }

    public init(_ action: Action, _ targets: [Target] = []) {
        self.action = action
        self.targets = targets
    }

    /// How many things the step touches (a `cat a b c` reads three notes).
    var count: Int {
        action == .readNote || action == .listFolder ? max(1, targets.count) : 1
    }

    /// The step touches something the agent may not see.
    var isProtected: Bool { targets.contains(.protected) }

    /// A merged line can say "notes" or "folders" only when all of it is that (not a file outside the vault or a
    /// protected item).
    var isAllOfOneKind: Bool {
        switch action {
        case .readNote: targets.allSatisfy { if case .note = $0 { true } else { false } }
        case .listFolder: targets.allSatisfy { if case .folder = $0 { true } else { false } }
        default: true
        }
    }
}

/// What decides whether the agent may see a path: the root of the vault and the answer for a vault-relative path
/// (locked, ignored, excluded from agents).
public struct AgentStepVisibility: Sendable {
    public var root: URL
    public var isHidden: @Sendable (String) -> Bool

    public init(root: URL, isHidden: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.root = root
        self.isHidden = isHidden
    }
}

/// The arguments a tool of the agent was called with, as far as they are needed to describe the step.
struct AgentStepCall {
    /// `read`, `edit`, ... as the agent reported it.
    var kind: AgentToolCard.Kind
    /// The name of the tool (`read_note`, `mcp__note62__search_notes`) and the title the agent gave the call.
    var name: String?
    var title: String?
    /// The paths of the call (`locations`), absolute or relative to the vault.
    var paths: [String]
    var input: JSONValue?
    /// Some text of the arguments named something the agent may not see (the step keeps no detail then).
    var unsafeInput = false
}

enum AgentStepDescriber {
    // MARK: Note62 tools

    /// The tools of Note62 (the direct API and the MCP server) by name.
    private static let note62Tools = [
        "read_note", "search_notes", "list_notes", "get_backlinks", "list_tasks", "list_tags", "update_task",
        "create_note", "propose_edit",
    ]

    /// The name of a Note62 tool in a name like `mcp__note62__read_note` or a title like `note62: read_note`.
    static func note62Tool(_ texts: [String?]) -> String? {
        for text in texts.compactMap({ $0?.lowercased() }) {
            if let tool = note62Tools.first(where: {
                text == $0 || text.hasSuffix("__" + $0) || text.hasSuffix(": " + $0)
            }) {
                return tool
            }
        }
        return nil
    }

    static func describe(note62 tool: String, input: JSONValue?, visibility: AgentStepVisibility) -> AgentStep {
        func path(_ key: String = "path") -> [AgentStep.Target] {
            guard let value = input?[key]?.stringValue, !value.isEmpty else { return [] }
            return [target(path: value, folder: false, visibility)]
        }
        let step: AgentStep
        switch tool {
        case "read_note": step = AgentStep(.readNote, path())
        case "search_notes": step = AgentStep(.searchNotes, query(input?["query"]?.stringValue))
        case "list_notes":
            if let tag = input?["tag"]?.stringValue, !tag.isEmpty {
                step = AgentStep(.searchNotes, query("#" + tag))
            } else {
                let folder = input?["folder"]?.stringValue ?? ""
                step = AgentStep(.listFolder, [target(path: folder, folder: true, visibility)])
            }
        case "get_backlinks": step = AgentStep(.backlinks, path())
        case "list_tasks": step = AgentStep(.listTasks)
        case "list_tags": step = AgentStep(.listTags)
        case "propose_edit": step = AgentStep(.proposeEdit, path())
        case "create_note": step = AgentStep(.createNote, path())
        default: step = AgentStep(.other)
        }
        return finalize(step, inputSafe: true)
    }

    // MARK: What the detail may show

    /// Sets what the detail of a step may show. Everything is closed by default: the command or the arguments only when
    /// no path in them is protected or outside the vault, and the result only for a read or a change of notes that are
    /// all inside the vault and visible. A search, a listing or a command never shows its result: it lists names and
    /// lines of files the agent may not see.
    static func finalize(_ step: AgentStep, inputSafe: Bool) -> AgentStep {
        var result = step
        let visible = !step.targets.contains { $0 == .protected || $0 == .outsideVault }
        result.showsInput = inputSafe && visible
        switch step.action {
        case .readNote, .editNote, .createNote, .deleteNote, .moveNote, .proposeEdit:
            result.showsOutput = inputSafe && visible && !step.targets.isEmpty
        default:
            result.showsOutput = false
        }
        return result
    }

    /// Whether a text of the agent (a command, a title, an argument) names nothing the agent may not see: every word
    /// that can be a path is checked, also inside quotes and scripts.
    static func isSafeText(_ text: String, visibility: AgentStepVisibility) -> Bool {
        var separators = CharacterSet.whitespacesAndNewlines
        separators.insert(charactersIn: "'\"`()[]{}<>=,;|&:")
        var checked = 0
        for token in text.prefix(4000).components(separatedBy: separators) where !token.isEmpty {
            var word = Substring(token)
            while word.hasPrefix("-") { word = word.dropFirst() }
            if word.isEmpty || word == "/dev/null" { continue }
            checked += 1
            if checked > 300 { return false }
            switch target(path: String(word), folder: false, visibility) {
            case .protected, .outsideVault: return false
            default: continue
            }
        }
        return true
    }

    /// Whether every text in the arguments of a call is safe (`isSafeText`).
    static func isSafeInput(_ input: JSONValue?, visibility: AgentStepVisibility) -> Bool {
        func safe(_ value: JSONValue, depth: Int) -> Bool {
            if depth > 4 { return false }
            switch value {
            case .string(let text): return isSafeText(text, visibility: visibility)
            case .array(let items): return items.allSatisfy { safe($0, depth: depth + 1) }
            case .object(let fields): return fields.values.allSatisfy { safe($0, depth: depth + 1) }
            default: return true
            }
        }
        return input.map { safe($0, depth: 0) } ?? true
    }

    /// The arguments a step is described from, shortened: the rest of the input (the text of a note that is written)
    /// is not kept.
    static func trimmed(_ input: JSONValue?) -> JSONValue? {
        let keys: Set<String> = [
            "command", "cmd", "file_path", "filePath", "path", "notebook_path", "source", "from", "pattern", "query",
            "q", "folder", "tag", "heading", "view", "directory", "dir",
        ]
        func cut(_ value: JSONValue) -> JSONValue? {
            switch value {
            case .string(let text): .string(String(text.prefix(2000)))
            case .array(let items): .array(items.prefix(40).compactMap(cut))
            default: nil
            }
        }
        guard let fields = input?.objectValue else { return nil }
        var kept: [String: JSONValue] = [:]
        for (key, value) in fields where keys.contains(key) {
            if let short = cut(value) { kept[key] = short }
        }
        return kept.isEmpty ? nil : .object(kept)
    }

    // MARK: Tools of ACP agents

    static func describe(_ call: AgentStepCall, visibility: AgentStepVisibility) -> AgentStep {
        if let tool = note62Tool([call.name, call.title]) {
            var step = describe(note62: tool, input: call.input, visibility: visibility)
            if call.unsafeInput { step = finalize(step, inputSafe: false) }
            return step
        }
        let safe = !call.unsafeInput
        func files() -> [AgentStep.Target] {
            var paths = call.paths
            if paths.isEmpty {
                for key in ["file_path", "filePath", "path", "notebook_path", "source", "from"] {
                    if let value = call.input?[key]?.stringValue, !value.isEmpty {
                        paths = [value]
                        break
                    }
                }
            }
            return paths.map { target(path: $0, folder: false, visibility) }
        }
        switch call.kind {
        case .read: return finalize(AgentStep(.readNote, files()), inputSafe: safe)
        case .edit: return finalize(AgentStep(.editNote, files()), inputSafe: safe)
        case .delete: return finalize(AgentStep(.deleteNote, files()), inputSafe: safe)
        case .move: return finalize(AgentStep(.moveNote, files()), inputSafe: safe)
        case .search:
            var targets: [AgentStep.Target] = []
            for key in ["pattern", "query", "q"] {
                if let value = call.input?[key]?.stringValue {
                    targets = query(value)
                    break
                }
            }
            for key in ["path", "directory", "dir", "folder"] {
                if let value = call.input?[key]?.stringValue, !value.isEmpty {
                    targets.append(target(path: value, folder: true, visibility))
                }
            }
            targets += call.paths.map { target(path: $0, folder: true, visibility) }
            let titleSafe = isSafeText(call.title ?? "", visibility: visibility)
            return finalize(AgentStep(.searchNotes, targets), inputSafe: safe && titleSafe)
        case .execute:
            if let command = commandString(call.input) {
                return describe(command: command, visibility: visibility, safe: safe)
            }
            // Without the arguments, only a title that is itself a plain read of the vault tells more.
            let title = call.title?.trimmingCharacters(in: CharacterSet(charactersIn: "` \n")) ?? ""
            if let step = recognized(command: title, visibility: visibility) {
                return finalize(step, inputSafe: safe && isSafeText(title, visibility: visibility))
            }
            return AgentStep(.runCommand)
        case .fetch, .think, .other:
            let action: AgentStep.Action = call.kind == .fetch ? .fetch : call.kind == .think ? .think : .other
            let titleSafe = isSafeText(call.title ?? "", visibility: visibility)
            return finalize(AgentStep(action), inputSafe: safe && titleSafe)
        }
    }

    private static func query(_ text: String?) -> [AgentStep.Target] {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return [] }
        return [.query(text)]
    }

    /// The shell command of `rawInput` (`command` as a text, or as a list of words: `["bash", "-lc", "cat x"]`).
    static func commandString(_ input: JSONValue?) -> String? {
        for key in ["command", "cmd"] {
            guard let value = input?[key] else { continue }
            if let text = value.stringValue { return text }
            if let words = value.arrayValue?.compactMap(\.stringValue), !words.isEmpty {
                if words.count >= 3, shells.contains(basename(words[0])), isShellFlag(words[1]) {
                    return words[2]
                }
                return words.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ")
            }
        }
        return nil
    }

    // MARK: Paths

    /// A path of the agent (absolute, relative to the vault, with `~` or `file://`) as a target. A path that leads out
    /// of the vault (also through a symbolic link) is `outsideVault`; one the agent may not see is `protected`.
    static func target(path raw: String, folder: Bool, _ visibility: AgentStepVisibility) -> AgentStep.Target {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? String(path.dropFirst(7)) }
        if path.hasPrefix("~"), path != "~", !path.hasPrefix("~/") { return .outsideVault }
        if path == "~" || path.hasPrefix("~/") { path = NSHomeDirectory() + path.dropFirst() }
        let root = visibility.root.standardizedFileURL
        let rootResolved = root.resolvingSymlinksInPath()
        var parts: [String]
        if path.hasPrefix("/") {
            let given = VaultPath.components(path)
            let foldedGiven = given.map(VaultPath.folded)
            let match = [root, rootResolved].map { VaultPath.components($0.path) }.first { base in
                foldedGiven.count >= base.count && zip(foldedGiven, base.map(VaultPath.folded)).allSatisfy { $0 == $1 }
            }
            guard let match else { return .outsideVault }
            parts = Array(given.dropFirst(match.count))
        } else {
            parts = VaultPath.components(path)
        }
        var resolved: [String] = []
        for part in parts where part != "." {
            if part == ".." {
                guard !resolved.isEmpty else { return .outsideVault }
                resolved.removeLast()
            } else {
                resolved.append(part)
            }
        }
        let relative = resolved.joined(separator: "/")
        if relative.isEmpty { return .folder("") }
        // A symbolic link inside the vault may lead outside it or into a folder the agent may not see.
        let real = VaultPath.components(root.appendingPathComponent(relative).resolvingSymlinksInPath().path)
        let base = VaultPath.components(rootResolved.path)
        let foldedReal = real.map(VaultPath.folded)
        guard foldedReal.count >= base.count, zip(foldedReal, base.map(VaultPath.folded)).allSatisfy({ $0 == $1 })
        else { return .outsideVault }
        let realRelative = real.dropFirst(base.count).joined(separator: "/")
        for candidate in [relative, realRelative] where !candidate.isEmpty {
            let isInternal = VaultPath.components(candidate).contains { VaultPath.folded($0) == ".note62" }
            if isInternal || AgentNoteAccess.isLocked(candidate) || visibility.isHidden(candidate) { return .protected }
        }
        if folder { return .folder(relative) }
        if relative.lowercased().hasSuffix(".md") { return .note(String(relative.dropLast(3))) }
        return .file(relative)
    }
}

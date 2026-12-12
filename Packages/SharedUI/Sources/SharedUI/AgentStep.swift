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

    public init(_ action: Action, _ targets: [Target] = []) {
        self.action = action
        self.targets = targets
    }

    /// How many things the step touches (a `cat a b c` reads three notes).
    var count: Int {
        action == .readNote || action == .listFolder ? max(1, targets.count) : 1
    }

    /// The step touches something the agent may not see: nothing about it is kept for the detail.
    var isProtected: Bool { targets.contains(.protected) }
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
        switch tool {
        case "read_note": return AgentStep(.readNote, path())
        case "search_notes": return AgentStep(.searchNotes, query(input?["query"]?.stringValue))
        case "list_notes":
            if let tag = input?["tag"]?.stringValue, !tag.isEmpty { return AgentStep(.searchNotes, query("#" + tag)) }
            let folder = input?["folder"]?.stringValue ?? ""
            return AgentStep(.listFolder, [target(path: folder, folder: true, visibility)])
        case "get_backlinks": return AgentStep(.backlinks, path())
        case "list_tasks": return AgentStep(.listTasks)
        case "list_tags": return AgentStep(.listTags)
        case "propose_edit", "update_task": return AgentStep(tool == "update_task" ? .other : .proposeEdit, path())
        case "create_note": return AgentStep(.createNote, path())
        default: return AgentStep(.other)
        }
    }

    // MARK: Tools of ACP agents

    static func describe(_ call: AgentStepCall, visibility: AgentStepVisibility) -> AgentStep {
        if let tool = note62Tool([call.name, call.title]) {
            return describe(note62: tool, input: call.input, visibility: visibility)
        }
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
        case .read: return AgentStep(.readNote, files())
        case .edit:
            return AgentStep(.editNote, files())
        case .delete: return AgentStep(.deleteNote, files())
        case .move: return AgentStep(.moveNote, files())
        case .search:
            for key in ["pattern", "query", "q"] {
                if let value = call.input?[key]?.stringValue { return AgentStep(.searchNotes, query(value)) }
            }
            return AgentStep(.searchNotes)
        case .execute:
            if let command = commandString(call.input) {
                return describe(command: command, visibility: visibility)
            }
            // Without the arguments, only a title that is itself a plain read of the vault tells more.
            let title = call.title?.trimmingCharacters(in: CharacterSet(charactersIn: "` \n")) ?? ""
            if let step = recognized(command: title, visibility: visibility) { return step }
            return AgentStep(.runCommand)
        case .fetch: return AgentStep(.fetch)
        case .think: return AgentStep(.think)
        case .other: return AgentStep(.other)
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
                if words.count >= 3, shells.contains(basename(words[0])), words[1].hasSuffix("c") {
                    return words[2]
                }
                return words.map { $0.contains(" ") ? "'\($0)'" : $0 }.joined(separator: " ")
            }
        }
        return nil
    }

    // MARK: Paths

    /// A path of the agent (absolute, relative to the vault, with `~` or `file://`) as a target.
    static func target(path raw: String, folder: Bool, _ visibility: AgentStepVisibility) -> AgentStep.Target {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? String(path.dropFirst(7)) }
        if path == "~" || path.hasPrefix("~/") { path = NSHomeDirectory() + path.dropFirst() }
        let rootPath = visibility.root.standardizedFileURL.path
        var parts: [String]
        if path.hasPrefix("/") {
            let given = VaultPath.components(path)
            let base = VaultPath.components(rootPath)
            guard given.count >= base.count, Array(given.prefix(base.count)) == base else { return .outsideVault }
            parts = Array(given.dropFirst(base.count))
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
        let isInternal = resolved.contains { VaultPath.folded($0) == ".note62" }
        if isInternal || AgentNoteAccess.isLocked(relative) || visibility.isHidden(relative) { return .protected }
        if folder { return .folder(relative) }
        if relative.lowercased().hasSuffix(".md") { return .note(String(relative.dropLast(3))) }
        return .file(relative)
    }

    // MARK: Shell commands

    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]
    private static let readers: Set<String> = ["cat", "bat", "batcat", "less", "more", "head", "tail", "tac", "nl"]
    private static let lister: Set<String> = ["ls", "tree", "dir", "exa", "eza", "lsd"]
    private static let searchers: Set<String> = ["rg", "grep", "egrep", "fgrep", "ag", "ack"]
    /// Programs that may follow a pipe without changing what the command does to the vault.
    private static let filters: Set<String> = [
        "head", "tail", "wc", "sort", "uniq", "cut", "tr", "nl", "grep", "egrep", "fgrep", "rg", "column", "tac",
    ]
    /// Options of a search that take the next word as their value.
    private static let valueFlags: Set<String> = [
        "-A", "-B", "-C", "-m", "-g", "-t", "-T", "-d", "-j", "-M", "--glob", "--type", "--type-not", "--include",
        "--exclude", "--exclude-dir", "--max-count", "--context", "--after-context", "--before-context",
        "--directories", "--threads", "--max-depth", "--max-columns", "--iglob",
    ]

    static func basename(_ program: String) -> String {
        (program as NSString).lastPathComponent
    }

    /// A shell command as a step: a plain read, listing or search of the vault is described as that, anything else is
    /// "running a command" with the name of the program.
    static func describe(command: String, visibility: AgentStepVisibility) -> AgentStep {
        if let step = recognized(command: command, visibility: visibility) { return step }
        let program = ShellCommand.parse(command)?.commands.first(where: { !$0.isChangeDirectory })?.program
        return AgentStep(.runCommand, program.map { [.program($0)] } ?? [])
    }

    static func recognized(command: String, visibility: AgentStepVisibility, depth: Int = 0) -> AgentStep? {
        guard let parsed = ShellCommand.parse(command), !parsed.isUnsafe else { return nil }
        var base = ""
        var steps: [AgentStep] = []
        for item in parsed.commands {
            if item.isPiped {
                // What follows a pipe only reshapes the output of the command before it.
                guard let program = item.program, filters.contains(program) else { return nil }
                continue
            }
            if item.isChangeDirectory {
                guard item.words.count == 2 else { return nil }
                base =
                    item.words[1].hasPrefix("/") || item.words[1].hasPrefix("~")
                    ? item.words[1] : join(base, item.words[1])
                continue
            }
            guard let program = item.program else { return nil }
            if shells.contains(program), depth < 2 {
                // `bash -lc "cat x"`
                guard let flag = item.words.dropFirst().first(where: { $0.hasPrefix("-") }), flag.hasSuffix("c"),
                    let script = item.words.drop(while: { !$0.hasPrefix("-") || !$0.hasSuffix("c") }).dropFirst().first,
                    let step = recognized(command: script, visibility: visibility, depth: depth + 1)
                else { return nil }
                steps.append(step)
                continue
            }
            guard let step = recognize(item, program: program, base: base, visibility: visibility) else { return nil }
            steps.append(step)
        }
        guard let first = steps.first else { return nil }
        guard steps.allSatisfy({ $0.action == first.action }) else { return nil }
        // Two searches in one command are not one search.
        if first.action == .searchNotes, steps.count > 1 { return nil }
        return AgentStep(first.action, steps.flatMap(\.targets))
    }

    private static func join(_ base: String, _ path: String) -> String {
        base.isEmpty ? path : base + "/" + path
    }

    /// The paths in the words of a command (the options and the values of options are not paths).
    private static func operands(_ words: ArraySlice<String>, valueOptions: Set<String> = []) -> [String] {
        var result: [String] = []
        var skipNext = false
        var onlyOperands = false
        for word in words {
            if skipNext {
                skipNext = false
                continue
            }
            if !onlyOperands, word == "--" {
                onlyOperands = true
            } else if !onlyOperands, word.hasPrefix("-"), word.count > 1 {
                if valueOptions.contains(word) { skipNext = true }
            } else {
                result.append(word)
            }
        }
        return result
    }

    private static func hasPattern(_ word: String) -> Bool {
        word.contains { "*?[]{}$".contains($0) }
    }

    // swiftlint:disable:next cyclomatic_complexity
    private static func recognize(
        _ item: ShellCommand.Command, program: String, base: String, visibility: AgentStepVisibility
    ) -> AgentStep? {
        let words = item.words.dropFirst()
        func targets(_ paths: [String], folder: Bool) -> [AgentStep.Target]? {
            guard !paths.contains(where: hasPattern) else { return nil }
            return paths.map {
                target(path: $0.hasPrefix("/") || $0.hasPrefix("~") ? $0 : join(base, $0), folder: folder, visibility)
            }
        }
        if readers.contains(program) {
            let paths = operands(words, valueOptions: ["-n", "-c", "-s", "-w"])
            guard !paths.isEmpty, let found = targets(paths, folder: false) else { return nil }
            return AgentStep(.readNote, found)
        }
        if program == "sed" {
            // `sed -n '1,20p' file` reads; anything that edits does not.
            let flags = words.filter { $0.hasPrefix("-") }
            guard flags.contains("-n"), !flags.contains(where: { $0.hasPrefix("-i") || $0.hasPrefix("--in-place") }),
                !flags.contains(where: { $0 == "-e" || $0 == "-f" })
            else { return nil }
            let paths = Array(operands(words).dropFirst())
            guard !paths.isEmpty, let found = targets(paths, folder: false) else { return nil }
            return AgentStep(.readNote, found)
        }
        if lister.contains(program) {
            let paths = operands(words)
            guard let found = targets(paths.isEmpty ? [""] : paths, folder: true) else { return nil }
            return AgentStep(.listFolder, found)
        }
        if program == "find" {
            var paths: [String] = []
            var rest = words[...]
            while let word = rest.first, !word.hasPrefix("-"), word != "(", word != "!" {
                paths.append(word)
                rest = rest.dropFirst()
            }
            let expression = Array(rest)
            guard
                !expression.contains(where: {
                    ["-exec", "-execdir", "-ok", "-okdir", "-delete", "-fprint", "-fls"].contains($0)
                })
            else { return nil }
            let nameFlags: Set<String> = ["-name", "-iname", "-path", "-ipath", "-regex"]
            if let index = expression.firstIndex(where: { nameFlags.contains($0) }), index + 1 < expression.count {
                return AgentStep(.searchNotes, query(expression[index + 1]))
            }
            guard let found = targets(paths.isEmpty ? [""] : paths, folder: true) else { return nil }
            return AgentStep(.listFolder, found)
        }
        if searchers.contains(program) {
            var pattern: String?
            var skipNext = false
            var expectPattern = false
            var onlyOperands = false
            for word in words {
                if skipNext {
                    skipNext = false
                    continue
                }
                if expectPattern {
                    pattern = word
                    expectPattern = false
                } else if !onlyOperands, word == "--" {
                    onlyOperands = true
                } else if !onlyOperands, word == "-e" || word == "--regexp" {
                    expectPattern = true
                } else if !onlyOperands, word.hasPrefix("-"), word.count > 1 {
                    if valueFlags.contains(word) { skipNext = true }
                } else if pattern == nil {
                    pattern = word
                }
            }
            guard let pattern, !pattern.isEmpty else { return nil }
            return AgentStep(.searchNotes, [.query(pattern)])
        }
        return nil
    }
}

/// A very small reader of shell command lines: words, quotes, the operators that join commands, and whether the line
/// does something this reader does not follow (substitution, redirection into a file, a background job).
struct ShellCommand {
    struct Command {
        var words: [String]
        /// The command follows a `|`.
        var isPiped: Bool

        /// The program, without the folder and without the assignments of environment variables before it.
        var program: String? {
            guard let word = words.first(where: { !Self.isAssignment($0) }) else { return nil }
            let name = AgentStepDescriber.basename(word)
            guard let first = name.unicodeScalars.first, CharacterSet.alphanumerics.contains(first) else { return nil }
            return String(name.prefix(40))
        }

        var isChangeDirectory: Bool { words.first == "cd" }

        private static func isAssignment(_ word: String) -> Bool {
            guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
            return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
        }
    }

    var commands: [Command]
    var isUnsafe: Bool

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    static func parse(_ line: String) -> ShellCommand? {
        var commands: [Command] = []
        var words: [String] = []
        var word = ""
        var hasWord = false
        var piped = false
        var unsafe = false
        var quote: Character?
        var characters = Array(line)
        characters.append("\n")
        var index = 0

        func endWord() {
            if hasWord { words.append(word) }
            word = ""
            hasWord = false
        }
        func endCommand(nextPiped: Bool) {
            endWord()
            if !words.isEmpty { commands.append(Command(words: words, isPiped: piped)) }
            words = []
            piped = nextPiped
        }

        while index < characters.count {
            let character = characters[index]
            let next = index + 1 < characters.count ? characters[index + 1] : nil
            if let open = quote {
                if character == open {
                    quote = nil
                } else if open == "\"", character == "\\", let next, "\"\\$`".contains(next) {
                    word.append(next)
                    index += 1
                } else {
                    if open == "\"", character == "`" || (character == "$" && next == "(") { unsafe = true }
                    word.append(character)
                }
                index += 1
                continue
            }
            switch character {
            case "'", "\"":
                quote = character
                hasWord = true
            case "\\":
                if let next, next != "\n" {
                    word.append(next)
                    hasWord = true
                }
                index += 1
            case " ", "\t":
                endWord()
            case "\n", ";":
                endCommand(nextPiped: false)
            case "|":
                if next == "|" { index += 1 }
                endCommand(nextPiped: next != "|")
            case "&":
                if next == "&" {
                    index += 1
                    endCommand(nextPiped: false)
                } else {
                    unsafe = true
                    endWord()
                }
            case ">", "<":
                // `2>/dev/null`, `2>&1`: a redirection of the error output is harmless, a file is written.
                if hasWord, word.allSatisfy(\.isNumber) {
                    word = ""
                    hasWord = false
                } else {
                    endWord()
                }
                var target = ""
                var cursor = index + 1
                if character == ">", cursor < characters.count, characters[cursor] == ">" { cursor += 1 }
                if cursor < characters.count, characters[cursor] == "&" { cursor += 1 }
                while cursor < characters.count, characters[cursor] == " " { cursor += 1 }
                while cursor < characters.count, !" \t\n;|&<>".contains(characters[cursor]) {
                    target.append(characters[cursor])
                    cursor += 1
                }
                let harmless = character == ">" && (target == "/dev/null" || target == "1" || target == "2")
                if !harmless { unsafe = true }
                index = cursor - 1
            case "`", "(", ")", "{", "}":
                unsafe = true
                word.append(character)
                hasWord = true
            case "$":
                if next == "(" { unsafe = true }
                word.append(character)
                hasWord = true
            default:
                word.append(character)
                hasWord = true
            }
            index += 1
        }
        if quote != nil { return nil }
        endCommand(nextPiped: false)
        guard !commands.isEmpty else { return nil }
        return ShellCommand(commands: commands, isUnsafe: unsafe)
    }
}

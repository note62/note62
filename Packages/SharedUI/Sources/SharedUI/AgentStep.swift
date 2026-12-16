import AgentKit
import Foundation
import VaultKit

// What the agent is doing, in the words of a person (docs/08, docs/09): the panel shows "Reading note Journal/…" and
// not `cat "…"` with the whole output. This file is the meaning of a tool call; the wording is in `AgentStepText`.
// A step never carries the content of a note: only the name the agent gave, and only when the agent may see it.

/// One step of the agent as the panel describes it.
public struct AgentStep: Equatable, Sendable, Codable {
    public enum Action: String, Equatable, Sendable, Codable {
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

    public enum Target: Equatable, Sendable, Codable {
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

/// What decides whether the agent may see a path: the root of the vault, the answer for a vault-relative path
/// (locked, ignored, excluded from agents) and the folded names of everything protected (for the check of texts).
public struct AgentStepVisibility: Sendable {
    public var root: URL
    /// The root with the symbolic links resolved, computed once.
    let resolvedRoot: URL
    /// Whether the volume of the vault tells `Vault` and `vault` apart (then they are two folders, and a path with
    /// the other spelling of the root does not lead into the vault).
    let isCaseSensitive: Bool
    public var isHidden: @Sendable (String) -> Bool
    /// The same for a folder (a rule of the ignore file may name a folder only: `build/`).
    public var isHiddenFolder: @Sendable (String) -> Bool
    /// The folded paths of the excluded folders, the locked notes and folders and `.note62`: a text that contains one of
    /// them names something the agent may not see, however it is spelled.
    public var protectedNames: [String]

    public init(
        root: URL, isHidden: @escaping @Sendable (String) -> Bool = { _ in false },
        isHiddenFolder: (@Sendable (String) -> Bool)? = nil, protectedNames: [String] = [],
        isCaseSensitive: Bool? = nil
    ) {
        self.root = root
        let resolved = root.standardizedFileURL.resolvingSymlinksInPath()
        resolvedRoot = resolved
        // A volume that cannot be asked is treated as case sensitive: the stricter reading hides, never reveals.
        self.isCaseSensitive =
            isCaseSensitive
            ?? ((try? resolved.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
                .volumeSupportsCaseSensitiveNames ?? true)
        self.isHidden = isHidden
        self.isHiddenFolder = isHiddenFolder ?? isHidden
        self.protectedNames = (protectedNames + [".note62"]).map(VaultPath.folded).filter { !$0.isEmpty }
    }
}

extension AgentStepVisibility {
    /// Whether the components of a path start with the components of the root. The root itself is compared exactly
    /// (after Unicode normalization). On a volume that ignores case another spelling counts only when it is the same
    /// folder on disk, not by the text alone; only what is below the root is compared without regard to case (by the
    /// callers).
    func isInside(_ components: [String], base: [String]) -> Bool {
        guard components.count >= base.count else { return false }
        let normalized: (String) -> String = { $0.precomposedStringWithCanonicalMapping }
        let given = Array(components.prefix(base.count))
        if given.map(normalized) == base.map(normalized) { return true }
        guard !isCaseSensitive, given.map(VaultPath.folded) == base.map(VaultPath.folded) else { return false }
        return Self.isSameFolder("/" + given.joined(separator: "/"), "/" + base.joined(separator: "/"))
    }

    private static func isSameFolder(_ first: String, _ second: String) -> Bool {
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        guard let one = try? URL(fileURLWithPath: first).resourceValues(forKeys: keys).fileResourceIdentifier,
            let two = try? URL(fileURLWithPath: second).resourceValues(forKeys: keys).fileResourceIdentifier
        else { return false }
        return one.isEqual(two)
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
        "create_note", "propose_edit", "delete_note", "delete_file",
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
        case "delete_note", "delete_file": step = AgentStep(.deleteNote, path())
        default: step = AgentStep(.other)
        }
        return finalize(step, inputSafe: isSafeInput(input, visibility: visibility))
    }

    // MARK: What the detail may show

    /// Sets what the detail of a step may show. Everything is closed by default: the command or the arguments only when
    /// nothing in them is protected (a path outside the vault is the agent's own business and the person may see it:
    /// it is the only way to see what the agent ran), and the result only for a read or a change of notes or files
    /// that are all inside the vault and visible. A search, a listing or a command never shows its result: it lists
    /// names and lines of files the agent may not see. When the input is not safe, the query and the program name go
    /// too: what was searched in a folder the agent may not see is not told either.
    static func finalize(_ step: AgentStep, inputSafe: Bool) -> AgentStep {
        var result = step
        let visible = !step.targets.contains(.protected)
        let open = inputSafe && visible
        if !open {
            result.targets.removeAll {
                if case .query = $0 { true } else if case .program = $0 { true } else { false }
            }
        }
        result.showsInput = open
        switch step.action {
        case .readNote, .editNote, .createNote, .deleteNote, .moveNote, .proposeEdit:
            let files =
                !step.targets.isEmpty
                && step.targets.allSatisfy {
                    switch $0 {
                    case .note, .file: true
                    default: false
                    }
                }
            result.showsOutput = open && files
        default:
            result.showsOutput = false
        }
        return result
    }

    /// The most text that is looked through; more is not safe (it cannot be read word by word in good time).
    static let textLimit = 4000

    /// Whether a text names something the agent may not see, in any spelling: after the case and the Unicode form are
    /// folded and the quotes and backslashes taken out, it must not contain the name of a protected folder or note.
    static func namesProtected(_ text: String, visibility: AgentStepVisibility) -> Bool {
        let plain = VaultPath.folded(text.filter { !"\"'\\".contains($0) })
        let words = Set(plain.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        return visibility.protectedNames.contains { name in
            // A very short name would match inside any word: it counts only as a word of its own.
            name.count < 3 ? words.contains(name) : plain.contains(name)
        }
    }

    /// Whether a text (a command that is not a plain read, the title of a call, an argument) names nothing the agent may
    /// not see. It is read the way a shell reads it (quotes and backslashes are resolved) and every word is checked,
    /// also the part after an option letter, `=` or `@`. A word the shell would expand (`$`, `*`, `?`, `[`, `{`, `~`,
    /// a backtick) is not safe, as is a text that does not parse or is too long.
    static func isSafeText(_ text: String, visibility: AgentStepVisibility, base: String = "") -> Bool {
        guard text.count <= textLimit, let parsed = ShellCommand.parse(text), !parsed.isUnsafe,
            !namesProtected(text, visibility: visibility)
        else { return false }
        var checked = 0
        var folder = ""
        for command in parsed.commands {
            if command.isChangeDirectory, command.words.count == 2 {
                guard isReliableChangeDirectory(command.words[1]) else { return false }
                folder = join(folder, command.words[1])
            }
            for word in command.words {
                checked += 1
                if checked > 300 || hasExpansion(word) { return false }
                if namesProtected(word, visibility: visibility) { return false }
                for candidate in candidates(of: word) where !pathIsVisible(candidate, folder: folder, visibility) {
                    return false
                }
            }
        }
        return true
    }

    /// Whether the shell would expand the word (`$`, a glob, a backtick, `~user`); `~/` at its start is the home folder.
    private static func hasExpansion(_ word: String) -> Bool {
        let rest = word.hasPrefix("~/") ? word.dropFirst(2) : Substring(word)
        return rest.contains { "$*?[]{}~`".contains($0) }
    }

    /// The words of a word that may be a path: the word itself and what follows an option letter, `=`, `@`, `:` or `,`.
    private static func candidates(of word: String) -> [String] {
        var result: [String] = []
        var plain = Substring(word)
        while plain.hasPrefix("-") { plain = plain.dropFirst() }
        result.append(String(plain))
        if word.hasPrefix("-"), !word.hasPrefix("--"), word.count > 2 { result.append(String(word.dropFirst(2))) }
        for piece in plain.split(whereSeparator: { "=@:,".contains($0) }) where piece.count < plain.count {
            result.append(String(piece))
        }
        return result.filter { !$0.isEmpty && $0 != "/dev/null" }
    }

    private static func pathIsVisible(_ word: String, folder: String, _ visibility: AgentStepVisibility) -> Bool {
        let path = word.hasPrefix("/") || word.hasPrefix("~") || folder.isEmpty ? word : join(folder, word)
        if case .protected = target(path: path, folder: false, visibility) { return false }
        return true
    }

    /// Whether the arguments of a call name nothing the agent may not see. The arguments whose meaning is known are
    /// checked as that: a query only for a protected name, a path as a path. The others are read word by word; a long
    /// text of another argument (the text of a note that is written) is not looked through.
    static func isSafeInput(_ input: JSONValue?, visibility: AgentStepVisibility) -> Bool {
        guard let fields = input?.objectValue else { return true }
        let queryKeys: Set<String> = ["pattern", "query", "q", "tag", "heading", "view"]
        // The words of the agent about the call (`description` of a shell call: "Count the notes (all of them)?") are a
        // sentence, not a command: read as a shell command, a bracket or a question mark would close the whole input.
        // They are only checked for protected names, and they are never shown.
        let proseKeys: Set<String> = ["description", "reason", "explanation", "justification"]
        let pathKeys: Set<String> = [
            "path", "file_path", "filePath", "notebook_path", "source", "from", "folder", "directory", "dir",
        ]
        func safe(_ value: JSONValue, key: String, depth: Int) -> Bool {
            if depth > 4 { return false }
            switch value {
            case .string(let text):
                if text.count > textLimit { return false }
                // A string the step could not keep whole is not classified from a part of it.
                if text.count > keptLimit { return false }
                if ["command", "cmd"].contains(key) { return true }
                if queryKeys.contains(key) || proseKeys.contains(key) {
                    return !namesProtected(text, visibility: visibility)
                }
                if pathKeys.contains(key) {
                    if namesProtected(text, visibility: visibility) { return false }
                    if case .protected = target(path: text, folder: true, visibility) { return false }
                    return true
                }
                if text.count > 400 { return true }
                return isSafeText(text, visibility: visibility)
            case .array(let items):
                // An array the step could not keep whole is not classified from a part of it.
                if items.count > keptItems { return false }
                return items.allSatisfy { safe($0, key: key, depth: depth + 1) }
            case .object(let nested): return nested.allSatisfy { safe($0.value, key: $0.key, depth: depth + 1) }
            default: return true
            }
        }
        return fields.allSatisfy { safe($0.value, key: $0.key, depth: 0) }
    }

    /// The arguments a step is described from, shortened: the rest of the input (the text of a note that is written)
    /// is not kept.
    /// The longest string of the arguments that is kept; a longer one is dropped, never cut.
    static let keptLimit = 2000
    /// The most items of an array of the arguments that are kept; a longer array is not classified (never cut).
    static let keptItems = 40

    /// The arguments of a call after an update: what the update brings on top of what is known. An update with
    /// other fields (or none) does not take back the command the agent sent before.
    static func merged(_ known: JSONValue?, with update: JSONValue?) -> JSONValue? {
        guard let fresh = trimmed(update) else { return known }
        guard case .object(let old)? = known, case .object(let new) = fresh else { return fresh }
        return .object(old.merging(new) { _, new in new })
    }

    static func trimmed(_ input: JSONValue?) -> JSONValue? {
        let keys: Set<String> = [
            "command", "cmd", "file_path", "filePath", "path", "notebook_path", "source", "from", "pattern", "query",
            "q", "folder", "tag", "heading", "view", "directory", "dir",
        ]
        func cut(_ value: JSONValue) -> JSONValue? {
            switch value {
            case .string(let text): text.count > keptLimit ? nil : .string(text)
            case .array(let items): .array(items.prefix(keptItems).compactMap(cut))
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

    /// The paths a call names: `locations` and every argument that is a path, each once. The policy and the card of a
    /// request use the same list, so what is checked is what the person sees.
    static func targetPaths(paths given: [String], input: JSONValue?) -> [String] {
        var paths = given
        let keys = [
            "file_path", "filePath", "path", "notebook_path", "source", "from", "to", "dest", "destination", "target",
            "new_path", "old_path", "directory", "dir", "folder",
        ]
        for key in keys {
            if let value = input?[key]?.stringValue, !value.isEmpty, !paths.contains(value) { paths.append(value) }
        }
        for key in ["paths", "files"] {
            let listed = input?[key]?.arrayValue?.compactMap(\.stringValue) ?? []
            for value in listed where !paths.contains(value) { paths.append(value) }
        }
        return paths
    }

    static func targetPaths(of call: ACPToolCall) -> [String] {
        targetPaths(paths: (call.locations ?? []).map(\.path), input: call.rawInput)
    }

    static func describe(_ call: AgentStepCall, visibility: AgentStepVisibility) -> AgentStep {
        if let tool = note62Tool([call.name, call.title]) {
            var step = describe(note62: tool, input: call.input, visibility: visibility)
            if call.unsafeInput { step = finalize(step, inputSafe: false) }
            return step
        }
        let safe = !call.unsafeInput
        func files() -> [AgentStep.Target] {
            // The paths of the call are all the places it names (`locations` and every argument that is a path), each
            // looked at on its own: one innocent path does not vouch for another.
            let paths = targetPaths(paths: call.paths, input: call.input)
            return paths.map { target(path: $0, folder: false, visibility) }
        }
        switch call.kind {
        case .read: return finalize(AgentStep(.readNote, files()), inputSafe: safe)
        case .edit: return finalize(AgentStep(.editNote, files()), inputSafe: safe)
        case .delete: return finalize(AgentStep(.deleteNote, files()), inputSafe: safe)
        case .move: return finalize(AgentStep(.moveNote, files()), inputSafe: safe)
        case .search: return describeSearch(call, safe: safe, visibility: visibility)
        case .execute:
            if let command = commandString(call.input) {
                return describe(command: command, visibility: visibility, safe: safe)
            }
            // Without the arguments, only a title that is itself a plain read of the vault tells more.
            let title = call.title?.trimmingCharacters(in: CharacterSet(charactersIn: "` \n")) ?? ""
            if let step = recognized(command: title, visibility: visibility) {
                return finalize(step, inputSafe: safe && titleIsSafe(title, visibility))
            }
            // The agent sent no command: what it sent (its title) is what the detail shows.
            return finalize(AgentStep(.runCommand), inputSafe: safe && titleIsSafe(call.title, visibility))
        case .other where commandString(call.input) != nil:
            // An agent that does not say `execute` but sends a command is running one.
            return describe(command: commandString(call.input) ?? "", visibility: visibility, safe: safe)
        case .fetch, .think, .other:
            let action: AgentStep.Action = call.kind == .fetch ? .fetch : call.kind == .think ? .think : .other
            let titleSafe = titleIsSafe(call.title, visibility)
            return finalize(AgentStep(action), inputSafe: safe && titleSafe)
        }
    }

    /// A search: what was searched for and where (the arguments, the locations and the paths named in the title).
    private static func describeSearch(
        _ call: AgentStepCall, safe: Bool, visibility: AgentStepVisibility
    ) -> AgentStep {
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
        // A path in the title (`Search for 'x' in ~/notes.md`): the app shows the vault as relative paths, so an
        // absolute one is not in it.
        // Not the searched text itself (`Search for '/api/login' in Garden.md`), and not when the arguments or the
        // locations already name where it is searched.
        let searched = ["pattern", "query", "q"].compactMap { call.input?[$0]?.stringValue }
        let placeIsKnown = targets.contains { if case .query = $0 { false } else { true } }
        for path in absolutePaths(in: call.title) where !placeIsKnown {
            if searched.contains(where: { $0.contains(path) }) { continue }
            if ["'", "\"", "“", "‘", "`"].contains(where: { (call.title ?? "").contains("for \($0)\(path)") }) {
                continue
            }
            let found = target(path: path, folder: false, visibility)
            if !targets.contains(found) { targets.append(found) }
        }
        let titleSafe = titleIsSafe(call.title, visibility)
        return finalize(AgentStep(.searchNotes, targets), inputSafe: safe && titleSafe)
    }

    /// Whether the text of an error names nothing the agent may not see: no protected name in any spelling (as in
    /// `namesProtected`) and no word that is a path to a protected note, folder or the index. The text of a failed
    /// command can hold what the command printed (`cat Private.md` that failed half way), so this is the filter between
    /// that and the panel and the history. It is not a proof: a text that holds the content of a note without naming it
    /// cannot be told, which is why the text is short and why it is shown only when the call itself is open.
    static func isSafeErrorText(_ text: String, visibility: AgentStepVisibility) -> Bool {
        guard text.count <= textLimit, !namesProtected(text, visibility: visibility) else { return false }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`()[]<>,;:=|&"))
        // Every word may be a path in the vault, also one without a slash or an extension: a symbolic link inside the
        // vault (`alias`) leads to a note or a folder the agent may not see under another name. The words are looked up
        // once each; a text with more of them than a message of this size has is not trusted.
        var words = Set<String>()
        for word in text.components(separatedBy: separators) where !word.isEmpty {
            let path = word.trimmingCharacters(in: CharacterSet(charactersIn: ".!?,"))
            if !path.isEmpty { words.insert(path) }
        }
        guard words.count <= maxCheckedWords else { return false }
        for path in words {
            if case .protected = target(path: path, folder: false, visibility) { return false }
        }
        return true
    }

    /// The most different words of an error text that are looked up as paths.
    static let maxCheckedWords = 600

    /// The title the agent gave a call is a sentence, not a command: it is only checked for protected names.
    private static func titleIsSafe(_ title: String?, _ visibility: AgentStepVisibility) -> Bool {
        guard let title else { return true }
        return title.count <= textLimit && !namesProtected(title, visibility: visibility)
    }

    /// The words of a title that are absolute paths (`/…` or `~/…`) after the quotes and the punctuation are taken off.
    static func absolutePaths(in title: String?) -> [String] {
        guard let title else { return [] }
        return title.split(whereSeparator: \.isWhitespace).compactMap { word in
            let plain = word.trimmingCharacters(in: CharacterSet(charactersIn: "`'\"“”‘’()[]<>,;:"))
            guard plain.hasPrefix("/") || plain.hasPrefix("~/"), plain.count > 2,
                plain.contains(where: { $0.isLetter || $0.isNumber })
            else { return nil }
            return plain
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
                // Every word is quoted, so that a `#`, a `;` or a space in one stays part of it.
                return words.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
            }
        }
        return nil
    }

    // MARK: Paths

    private static func isSymbolicLink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    /// A path of the agent (absolute, relative to the vault, with `~` or `file://`) as a target. A path that leads out
    /// of the vault (also through a symbolic link) is `outsideVault`; one the agent may not see is `protected`.
    static func target(path raw: String, folder: Bool, _ visibility: AgentStepVisibility) -> AgentStep.Target {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("file://") { path = URL(string: path)?.path ?? String(path.dropFirst(7)) }
        if path.hasPrefix("~"), path != "~", !path.hasPrefix("~/") { return .outsideVault }
        if path == "~" || path.hasPrefix("~/") { path = NSHomeDirectory() + path.dropFirst() }
        let root = visibility.root.standardizedFileURL
        let rootResolved = visibility.resolvedRoot
        var parts: [String]
        if path.hasPrefix("/") {
            let given = VaultPath.components(path)
            let match = [root, rootResolved].map { VaultPath.components($0.path) }.first { base in
                visibility.isInside(given, base: base)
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
                // `..` after a symbolic link goes up from where the link leads, not from where it stands.
                if isSymbolicLink(root.appendingPathComponent(resolved.joined(separator: "/"))) { return .outsideVault }
                resolved.removeLast()
            } else {
                resolved.append(part)
            }
        }
        let relative = resolved.joined(separator: "/")
        if relative.isEmpty { return .folder("") }
        // A symbolic link inside the vault may lead outside it or into a folder the agent may not see.
        let realURL = root.appendingPathComponent(relative).resolvingSymlinksInPath()
        let real = VaultPath.components(realURL.path)
        let base = VaultPath.components(rootResolved.path)
        guard visibility.isInside(real, base: base) else { return .outsideVault }
        let realRelative = real.dropFirst(base.count).joined(separator: "/")
        var isDirectory: ObjCBool = false
        let isFolder =
            folder
            || (FileManager.default.fileExists(atPath: realURL.path, isDirectory: &isDirectory)
                && isDirectory.boolValue)
        for candidate in [relative, realRelative] where !candidate.isEmpty {
            let isInternal = VaultPath.components(candidate).contains { VaultPath.folded($0) == ".note62" }
            // A path that does not exist yet may be a folder or a file: both rules apply.
            let hidden = visibility.isHidden(candidate) || visibility.isHiddenFolder(candidate)
            if isInternal || hidden || AgentNoteAccess.isLocked(candidate) { return .protected }
        }
        if isFolder { return .folder(relative) }
        if relative.lowercased().hasSuffix(".md") { return .note(String(relative.dropLast(3))) }
        return .file(relative)
    }
}

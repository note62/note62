import AgentKit
import Foundation
import VaultKit

// Shell commands as steps: which of them count as a plain read, listing or search (everything else is a command).

extension AgentStepDescriber {
    // MARK: Shell commands

    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]

    /// `-c`, `-lc`, `-ic`: the short options of a shell that end with the script.
    static func isShellFlag(_ word: String) -> Bool {
        guard word.hasPrefix("-"), !word.hasPrefix("--"), word.count > 1 else { return false }
        return word.dropFirst().allSatisfy(\.isLetter) && word.contains("c")
    }

    static func basename(_ program: String) -> String {
        (program as NSString).lastPathComponent
    }

    /// A shell command as a step: a plain read, listing or search of the vault is described as that, anything else is
    /// "running a command" with the name of the program (when nothing in the command is protected).
    static func describe(command: String, visibility: AgentStepVisibility, safe: Bool = true) -> AgentStep {
        if let step = recognized(command: command, visibility: visibility) {
            // The pattern and the values of options are not paths: the targets say whether a path is protected, and the
            // text must not name anything protected in any spelling.
            let ok = safe && command.count <= textLimit && !namesProtected(command, visibility: visibility)
            return finalize(step, inputSafe: ok)
        }
        let textSafe = safe && isSafeText(command, visibility: visibility)
        // The program is named only when the whole command is one command: after `a; b` the first one says too little.
        var program: String?
        if textSafe, let parsed = ShellCommand.parse(command), parsed.commands.count == 1 {
            program = parsed.commands.first?.program
        }
        return finalize(AgentStep(.runCommand, program.map { [.program($0)] } ?? []), inputSafe: textSafe)
    }

    static func recognized(
        command: String, visibility: AgentStepVisibility, depth: Int = 0, base start: String = ""
    ) -> AgentStep? {
        guard let parsed = ShellCommand.parse(command), !parsed.isUnsafe else { return nil }
        var base = start
        var steps: [AgentStep] = []
        for item in parsed.commands {
            if item.hasAssignment { return nil }
            if item.isPiped {
                // What follows a pipe only reshapes the output of the command before it.
                guard isFilter(item) else { return nil }
                continue
            }
            if item.isChangeDirectory {
                guard item.words.count == 2 else { return nil }
                let folder = item.words[1]
                // The shell expands the operand (`$HOME`, `~user`, a glob, a command), so it is not a folder name.
                guard isReliableChangeDirectory(folder) else { return nil }
                base = folder.hasPrefix("/") ? folder : join(base, folder)
                continue
            }
            guard let program = item.program else { return nil }
            if shells.contains(program) {
                // `bash -lc "cat x"`
                let arguments = Array(item.words.dropFirst())
                guard depth < 2, arguments.count == 2, isShellFlag(arguments[0]),
                    let step = recognized(command: arguments[1], visibility: visibility, depth: depth + 1, base: base)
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

    /// Whether `cd <operand>` goes where its text says. Not so with an expansion, with `-`, `+1` or `=name` (the
    /// directory stack of zsh), and with a bare relative name: `CDPATH` may send it to another folder, and it cannot
    /// be ruled out here. A path that starts with `/`, `./` or `../` is exact.
    static func isReliableChangeDirectory(_ operand: String) -> Bool {
        if operand.contains(where: { "$`~*?[]{}()<>|&;\\!".contains($0) }) { return false }
        guard let first = operand.first, !"-+=".contains(first) else { return false }
        return operand == "." || operand == ".." || operand.hasPrefix("/") || operand.hasPrefix("./")
            || operand.hasPrefix("../")
    }

    static func join(_ base: String, _ path: String) -> String {
        base.isEmpty ? path : base + "/" + path
    }

    static func hasPattern(_ word: String) -> Bool {
        // `~user` is expanded by the shell; `~/…` is the home folder.
        word.contains { "*?[]{}$".contains($0) } || (word.hasPrefix("~") && !word.hasPrefix("~/"))
    }

    /// The options a program is allowed to have in a command that counts as a read: single letters (`-ns`), the ones
    /// that take a value (`-n 20`, `-n20`), numbers (`-20`) and long options. Anything else is not recognized.
    struct Options {
        var letters = ""
        var valueLetters = ""
        var numeric = false
        var long: Set<String> = []
        var longWithValue: Set<String> = []
    }

    /// The words that are not options, or `nil` when an option is not allowed.
    static func operands(_ words: ArraySlice<String>, _ options: Options) -> [String]? {
        var result: [String] = []
        var onlyOperands = false
        var iterator = words.makeIterator()
        while let word = iterator.next() {
            if onlyOperands || !word.hasPrefix("-") || word == "-" {
                result.append(word)
            } else if word == "--" {
                // After the operands start, an option is not allowed (`sed -n 1p -i file`, `rg x --pre rm`).
                if !result.isEmpty { return nil }
                onlyOperands = true
            } else if !result.isEmpty {
                return nil
            } else if word.hasPrefix("--") {
                let name = String(word.split(separator: "=", maxSplits: 1).first ?? "")
                if options.long.contains(word) { continue }
                if options.longWithValue.contains(name) {
                    if !word.contains("=") { _ = iterator.next() }
                } else {
                    return nil
                }
            } else {
                let cluster = word.dropFirst()
                if options.numeric, cluster.allSatisfy(\.isNumber) { continue }
                var rest = cluster[...]
                while let letter = rest.first {
                    rest = rest.dropFirst()
                    if options.valueLetters.contains(letter) {
                        if rest.isEmpty { _ = iterator.next() }
                        break
                    } else if !options.letters.contains(letter) {
                        return nil
                    }
                }
            }
        }
        return result
    }

    static let readOptions: [String: Options] = [
        "cat": Options(letters: "nbsvAeETt"),
        "head": Options(letters: "qv", valueLetters: "nc", numeric: true),
        "tail": Options(letters: "qv", valueLetters: "nc", numeric: true),
        "tac": Options(),
    ]
    static let listOptions: [String: Options] = [
        "ls": Options(letters: "1aAlhFRtSrdGLpCxHs"),
        "tree": Options(letters: "adfFhiluqpsDCnNx", valueLetters: "LIP"),
    ]
    static let searchOptions = Options(
        letters: "inrRvlLcwFEHhsSuoqzIUax", valueLetters: "ABCmgtTdjM",
        long: [
            "--ignore-case", "--smart-case", "--line-number", "--no-line-number", "--files-with-matches",
            "--files-without-match", "--count", "--word-regexp", "--fixed-strings", "--hidden", "--no-ignore",
            "--files", "--no-heading", "--with-filename", "--no-filename", "--recursive", "--color=never",
            "--color=always", "--invert-match", "--only-matching",
        ],
        longWithValue: [
            "--glob", "--iglob", "--type", "--type-not", "--max-count", "--context", "--after-context",
            "--before-context", "--include", "--exclude", "--exclude-dir", "--max-depth",
        ])
    static let filterSearchOptions = Options(letters: "invcwFEHsq")
    static let findPlain: Set<String> = [
        "-print", "-o", "-or", "-a", "-and", "-not", "!", "(", ")", "-empty", "-depth",
    ]
    static let findValues: Set<String> = [
        "-name", "-iname", "-path", "-ipath", "-regex", "-type", "-maxdepth", "-mindepth", "-newer", "-mtime",
        "-mmin", "-size", "-perm", "-user", "-group",
    ]

    /// A command after a pipe that only reshapes what comes in (no file operands, nothing that writes).
    static func isFilter(_ item: ShellCommand.Command) -> Bool {
        guard let program = item.program else { return false }
        let words = item.words.dropFirst()
        switch program {
        case "head", "tail":
            return operands(words, readOptions[program] ?? Options())?.isEmpty == true
        case "wc":
            return operands(words, Options(letters: "lwcm"))?.isEmpty == true
        case "grep", "egrep", "fgrep", "rg":
            return operands(words, filterSearchOptions)?.count == 1
        default:
            return false
        }
    }

    static func recognize(
        _ item: ShellCommand.Command, program: String, base: String, visibility: AgentStepVisibility
    ) -> AgentStep? {
        let words = item.words.dropFirst()
        func targets(_ paths: [String], folder: Bool) -> [AgentStep.Target]? {
            guard !paths.contains(where: hasPattern) else { return nil }
            return paths.map {
                target(path: $0.hasPrefix("/") || $0.hasPrefix("~") ? $0 : join(base, $0), folder: folder, visibility)
            }
        }
        if let options = readOptions[program] {
            guard let paths = operands(words, options), !paths.isEmpty, let found = targets(paths, folder: false)
            else { return nil }
            return AgentStep(.readNote, found)
        }
        if program == "sed" {
            // `sed -n '1,20p' file` reads; any other script (`w file`, `e`) or option may write or run something.
            let arguments = Array(words)
            guard arguments.count >= 3, arguments[0] == "-n",
                arguments[1].range(of: #"^\d+(,\d+)?p$"#, options: .regularExpression) != nil,
                !arguments.dropFirst(2).contains(where: { $0.hasPrefix("-") }),
                let found = targets(Array(arguments.dropFirst(2)), folder: false)
            else { return nil }
            return AgentStep(.readNote, found)
        }
        if let options = listOptions[program] {
            guard let paths = operands(words, options),
                let found = targets(paths.isEmpty ? [""] : paths, folder: true)
            else { return nil }
            return AgentStep(.listFolder, found)
        }
        if program == "find" {
            var paths: [String] = []
            var rest = words[...]
            while let word = rest.first, !word.hasPrefix("-"), word != "(", word != "!" {
                paths.append(word)
                rest = rest.dropFirst()
            }
            var pattern: String?
            var iterator = rest.makeIterator()
            while let word = iterator.next() {
                if findPlain.contains(word) { continue }
                guard findValues.contains(word), let value = iterator.next() else { return nil }
                if pattern == nil, ["-name", "-iname", "-path", "-ipath", "-regex"].contains(word) { pattern = value }
            }
            guard let found = targets(paths.isEmpty ? [""] : paths, folder: true) else { return nil }
            if let pattern { return AgentStep(.searchNotes, [.query(pattern)] + found) }
            return AgentStep(.listFolder, found)
        }
        if ["rg", "grep", "egrep", "fgrep", "ag", "ack"].contains(program) {
            return recognizeSearch(Array(words), targets: targets)
        }
        return nil
    }

    static func recognizeSearch(
        _ words: [String], targets: ([String], Bool) -> [AgentStep.Target]?
    ) -> AgentStep? {
        // The pattern may come with `-e`; the other options are checked as the options of any search.
        var pattern: String?
        var others: [String] = []
        var index = 0
        while index < words.count {
            if words[index] == "-e" || words[index] == "--regexp" {
                guard index + 1 < words.count else { return nil }
                pattern = words[index + 1]
                index += 2
            } else {
                others.append(words[index])
                index += 1
            }
        }
        guard var operands = operands(others[...], searchOptions) else { return nil }
        if others.contains("--files") {
            guard let found = targets(operands.isEmpty ? [""] : operands, true) else { return nil }
            return AgentStep(.listFolder, found)
        }
        if pattern == nil, !operands.isEmpty { pattern = operands.removeFirst() }
        guard let pattern, !pattern.isEmpty, let found = targets(operands, false) else { return nil }
        return AgentStep(.searchNotes, [.query(pattern)] + found)
    }
}

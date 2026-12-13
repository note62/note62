import Foundation
import VaultKit

// What can be known about a shell command that is about to change something, at the level that lets the person allow
// it (docs/08, "Zápis mimo Note62"). The command is read the way a shell reads it, only as far as that is possible:
// what cannot be followed (a name made at run time, a program that runs what it is given, a recursion over a folder
// that holds a protected place) is not allowed to reach the person as an ordinary question. This is a best effort: it
// stops the known shapes, and the last check is always the person's.

/// The outcome of looking at a command.
enum ACPWriteCheck: Equatable {
    /// Nothing known is wrong: the person decides.
    case fine
    /// It touches a protected place (a locked note, an excluded folder, `.note62/`) or a folder that holds one.
    case protected
    /// What it touches cannot be told.
    case unverifiable
}

struct ACPCommandGuard {
    let visibility: AgentStepVisibility

    private struct Word {
        var text = ""
        /// The shell would change the word before use (`$`, a glob, `{a,b}`, a leading `~`, a substitution).
        var dynamic = false
    }

    private struct Simple {
        var words: [Word] = []
        var redirects: [Word] = []
    }

    private struct Reading {
        var commands: [Simple] = []
        /// A construct the reader does not follow (a group, a subshell, an unclosed quote).
        var opaque = false
    }

    static func check(_ command: String, visibility: AgentStepVisibility) -> ACPWriteCheck {
        ACPCommandGuard(visibility: visibility).check(command, depth: 0)
    }

    // MARK: Reading

    /// `"$(cat <<'EOF' … EOF)"`: the text of a commit message is data, not a command.
    private static let quotedHeredocSubstitution = try? NSRegularExpression(
        pattern: #"\$\(\s*cat\s+<<-?\s*(['"])([A-Za-z_][A-Za-z0-9_]*)\1[ \t]*\n(.*?)\n[ \t]*\2[ \t]*\n?\s*\)"#,
        options: [.dotMatchesLineSeparators])

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private func read(_ line: String) -> Reading {
        var text = line
        if let expression = Self.quotedHeredocSubstitution {
            let range = NSRange(text.startIndex..., in: text)
            text = expression.stringByReplacingMatches(in: text, range: range, withTemplate: "HEREDOC")
        }
        var reading = Reading()
        let characters = Array(text)
        var current = Simple()
        var word = Word()
        var hasWord = false
        var quote: Character?
        var redirectNext = false
        var pending: [(delimiter: String, quoted: Bool)] = []
        var index = 0

        func endWord() {
            if hasWord {
                if redirectNext { current.redirects.append(word) } else { current.words.append(word) }
                redirectNext = false
            }
            word = Word()
            hasWord = false
        }
        func endCommand() {
            endWord()
            redirectNext = false
            if !current.words.isEmpty || !current.redirects.isEmpty { reading.commands.append(current) }
            current = Simple()
        }
        func peek(_ offset: Int = 1) -> Character? {
            index + offset < characters.count ? characters[index + offset] : nil
        }
        func skipSubstitution() {
            // `$( … )`: taken as text of a changing word, up to the closing bracket.
            var depth = 0
            while index < characters.count {
                if characters[index] == "(" { depth += 1 }
                if characters[index] == ")" {
                    depth -= 1
                    if depth == 0 { return }
                }
                word.text.append(characters[index])
                index += 1
            }
            reading.opaque = true
        }

        while index < characters.count {
            let character = characters[index]
            if let open = quote {
                if character == open {
                    quote = nil
                } else if open == "\"", character == "\\", let next = peek(), "\"\\$`".contains(next) {
                    word.text.append(next)
                    index += 1
                } else {
                    if open == "\"", character == "`" || character == "$" { word.dynamic = true }
                    word.text.append(character)
                }
                index += 1
                continue
            }
            switch character {
            case "'", "\"":
                quote = character
                hasWord = true
            case "\\":
                if let next = peek(), next != "\n" {
                    word.text.append(next)
                    hasWord = true
                }
                index += 1
            case " ", "\t":
                endWord()
            case "\n", ";":
                endCommand()
                if character == "\n", !pending.isEmpty {
                    index = consumeHeredocs(characters, from: index + 1, pending: &pending, reading: &reading) - 1
                }
            case "&":
                if peek() == ">" {
                    endWord()
                    redirectNext = true
                    index += peek(2) == ">" ? 2 : 1
                } else {
                    if peek() == "&" { index += 1 }
                    endCommand()
                }
            case "|":
                if peek() == "|" || peek() == "&" { index += 1 }
                endCommand()
            case "(", ")":
                reading.opaque = true
            case "{", "}":
                if !hasWord, peek() == " " || peek() == "\n" || peek() == nil { reading.opaque = true }
                word.text.append(character)
                word.dynamic = true
                hasWord = true
            case "<":
                if peek() == "<", peek(2) != "<" {
                    index += 2
                    if index < characters.count, characters[index] == "-" { index += 1 }
                    while index < characters.count, characters[index] == " " { index += 1 }
                    var delimiter = ""
                    var quoted = false
                    while index < characters.count, !" \t\n;|&<>".contains(characters[index]) {
                        if "'\"\\".contains(characters[index]) {
                            quoted = true
                        } else {
                            delimiter.append(characters[index])
                        }
                        index += 1
                    }
                    pending.append((delimiter, quoted))
                    index -= 1
                } else {
                    if peek() == "<" { index += 2 }
                    endWord()
                }
            case ">":
                if hasWord, word.text.allSatisfy(\.isNumber) { word = Word(); hasWord = false } else { endWord() }
                if peek() == ">" || peek() == "|" { index += 1 }
                if peek() == "&", let target = peek(2), target.isNumber || target == "-" {
                    // `2>&1`: no file.
                    index += 2
                } else {
                    redirectNext = true
                }
            case "`":
                word.dynamic = true
                word.text.append(character)
                hasWord = true
            case "$":
                word.dynamic = true
                word.text.append(character)
                hasWord = true
                if peek() == "(" {
                    index += 1
                    skipSubstitution()
                }
            case "*", "?", "[", "]":
                word.dynamic = true
                word.text.append(character)
                hasWord = true
            case "~":
                if !hasWord { word.dynamic = true }
                word.text.append(character)
                hasWord = true
            case "#":
                if hasWord {
                    word.text.append(character)
                } else {
                    while index < characters.count, characters[index] != "\n" { index += 1 }
                    index -= 1
                }
            default:
                word.text.append(character)
                hasWord = true
            }
            index += 1
        }
        if quote != nil { reading.opaque = true }
        endCommand()
        return reading
    }

    /// The text of the heredocs that follow the line is data; a heredoc whose delimiter is not quoted is expanded, so
    /// a substitution in it is a command.
    private func consumeHeredocs(
        _ characters: [Character], from start: Int, pending: inout [(delimiter: String, quoted: Bool)],
        reading: inout Reading
    ) -> Int {
        var index = start
        for item in pending {
            var body = ""
            while index < characters.count {
                var line = ""
                while index < characters.count, characters[index] != "\n" {
                    line.append(characters[index])
                    index += 1
                }
                index += 1
                if line.trimmingCharacters(in: .whitespaces) == item.delimiter { break }
                body += line + "\n"
            }
            if !item.quoted, body.contains("$(") || body.contains("`") { reading.opaque = true }
        }
        pending = []
        return index
    }
}

// MARK: Looking at what a command does

extension ACPCommandGuard {
    /// Programs that run what they are given, or whose effect depends on what is made at run time.
    private static let opaquePrograms: Set<String> = ["xargs", "eval", "source", ".", "parallel"]
    /// Programs that run another one: what follows them is the command.
    private static let wrappers: Set<String> = [
        "env", "nohup", "time", "command", "builtin", "exec", "sudo", "nice", "timeout",
    ]
    private static let interpreters: Set<String> = [
        "python", "python2", "python3", "perl", "ruby", "node", "deno", "bun", "php", "lua", "osascript",
    ]
    private static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh"]
    private static let findActions: Set<String> = [
        "-delete", "-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls",
    ]
    /// `git` commands that only record, show or send: their operands are not looked at (`git add .` is usual).
    private static let plainGit: Set<String> = [
        "status", "diff", "log", "show", "add", "commit", "push", "pull", "fetch", "branch", "tag", "remote",
        "rev-parse", "rev-list", "blame", "describe", "ls-files", "shortlog", "grep",
    ]
    /// `git` commands that rewrite the working tree wherever it differs: not checked word by word, refused.
    private static let rewritingGit: Set<String> = ["clean", "checkout", "reset", "stash", "restore", "switch"]
    /// Programs that work on a whole folder at once: a folder operand reaches what is in it.
    private static let bulkPrograms: Set<String> = [
        "rm", "rmdir", "mv", "cp", "rsync", "chmod", "chown", "chgrp", "tar", "zip", "unzip", "ditto", "trash", "shred",
        "srm", "truncate", "ln",
    ]
    /// Programs whose words are text, not paths (only what they redirect to is).
    private static let textPrograms: Set<String> = ["echo", "printf", "true", "false", "date", "sleep", "test"]

    fileprivate func check(_ command: String, depth: Int) -> ACPWriteCheck {
        guard depth < 3, command.count <= AgentStepDescriber.textLimit else { return .unverifiable }
        let reading = read(command)
        var outcome = ACPWriteCheck.fine
        if reading.opaque { outcome = .unverifiable }
        var folder = ""
        for simple in reading.commands {
            outcome = merge(outcome, examine(simple, folder: &folder, depth: depth))
        }
        return outcome
    }

    private func merge(_ first: ACPWriteCheck, _ second: ACPWriteCheck) -> ACPWriteCheck {
        if first == .protected || second == .protected { return .protected }
        return first == .unverifiable || second == .unverifiable ? .unverifiable : .fine
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func examine(_ simple: Simple, folder: inout String, depth: Int) -> ACPWriteCheck {
        var outcome = ACPWriteCheck.fine
        for redirect in simple.redirects {
            outcome = merge(outcome, operand(redirect, folder: folder))
        }
        var words = simple.words[...]
        // `VAR=value command`
        while let first = words.first, Self.isAssignment(first.text) { words = words.dropFirst() }
        while let first = words.first, Self.wrappers.contains(Self.basename(first.text)), !first.dynamic {
            words = words.dropFirst()
            while let next = words.first, Self.isWrapperArgument(next.text) { words = words.dropFirst() }
        }
        guard let head = words.first else { return outcome }
        if head.dynamic { return .unverifiable }
        let program = Self.basename(head.text)
        let rest = Array(words.dropFirst())
        if program == "cd" {
            guard rest.count == 1, !rest[0].dynamic, rest[0].text != "-" else { return .unverifiable }
            let path = rest[0].text.hasPrefix("/") ? rest[0].text : AgentStepDescriber.join(folder, rest[0].text)
            folder = path
            return merge(outcome, operand(Word(text: path), folder: "", descend: false))
        }
        if Self.opaquePrograms.contains(program) { return .unverifiable }
        if Self.shells.contains(program) {
            if let flag = rest.firstIndex(where: { AgentStepDescriber.isShellFlag($0.text) }) {
                guard flag + 1 < rest.count, !rest[flag + 1].dynamic else { return .unverifiable }
                return merge(outcome, check(rest[flag + 1].text, depth: depth + 1))
            }
        }
        if Self.interpreters.contains(program), rest.contains(where: { Self.runsInlineCode($0.text) }) {
            return .unverifiable
        }
        if program == "find", rest.contains(where: { Self.findActions.contains($0.text) }) { return .unverifiable }
        if program == "rsync", rest.contains(where: { Self.isRsyncDeletion($0.text) }) { return .unverifiable }
        if program == "git" {
            let sub = Self.gitSubcommand(rest)
            if Self.rewritingGit.contains(sub ?? "") { return .unverifiable }
            if let sub, Self.plainGit.contains(sub) { return outcome }
        }
        if Self.textPrograms.contains(program) { return outcome }
        let bulk = Self.bulkPrograms.contains(program) || (program == "git" && Self.gitSubcommand(rest) != nil)
        for word in rest {
            outcome = merge(outcome, operand(word, folder: folder, descend: bulk))
        }
        return outcome
    }

    /// One path (a redirect, an operand of a command): protected, outside the vault, or fine.
    private func operand(_ word: Word, folder: String, descend: Bool = false) -> ACPWriteCheck {
        let text = word.text
        if Self.isURL(text) { return .fine }
        if word.dynamic { return .unverifiable }
        var outcome = ACPWriteCheck.fine
        for candidate in Self.candidates(of: text) where !Self.isHarmless(candidate) && !Self.isURL(candidate) {
            let path =
                candidate.hasPrefix("/") || candidate.hasPrefix("~")
                ? candidate : AgentStepDescriber.join(folder, candidate)
            switch AgentStepDescriber.target(path: path, folder: false, visibility) {
            case .protected:
                return .protected
            case .outsideVault:
                if !Self.isTemporary(path) { outcome = .unverifiable }
            case .folder(let relative), .file(let relative):
                // A name that does not exist yet (or is not a folder now) is still checked: a file has nothing below it.
                if descend, holdsProtected(relative) { return .protected }
            default:
                break
            }
        }
        return outcome
    }

    /// Whether a folder (or the vault itself) holds a protected place: a command that works on the whole of it would
    /// reach that place without naming it.
    private func holdsProtected(_ relative: String) -> Bool {
        let folded = VaultPath.components(relative).map(VaultPath.folded).joined(separator: "/")
        return visibility.protectedNames.contains { name in
            folded.isEmpty || name == folded || name.hasPrefix(folded + "/")
        }
    }

    private static func isWrapperArgument(_ word: String) -> Bool {
        word.hasPrefix("-") || isAssignment(word) || Double(word) != nil
    }

    private static func isRsyncDeletion(_ word: String) -> Bool {
        word.hasPrefix("--del") || word.hasPrefix("--remove-source")
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let equals = word.firstIndex(of: "="), equals != word.startIndex else { return false }
        return word[..<equals].allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func basename(_ word: String) -> String { (word as NSString).lastPathComponent }

    /// `-c`, `-e`, `-pe`, `-E`: the program runs the text that follows.
    private static func runsInlineCode(_ word: String) -> Bool {
        guard word.hasPrefix("-"), !word.hasPrefix("--"), word.count > 1 else { return false }
        return word.dropFirst().contains { "ceE".contains($0) }
    }

    private static func gitSubcommand(_ words: [Word]) -> String? {
        var index = 0
        while index < words.count {
            let text = words[index].text
            if text == "-C" || text == "-c" { index += 2; continue }
            if text.hasPrefix("-") { index += 1; continue }
            return text
        }
        return nil
    }

    /// `https://…` is an address, not a path (`file://` is one).
    private static func isURL(_ text: String) -> Bool {
        text.contains("://") && !text.lowercased().hasPrefix("file://")
    }

    private static func isHarmless(_ path: String) -> Bool { path.isEmpty || path == "/dev/null" }

    private static func isTemporary(_ path: String) -> Bool {
        let roots = ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders", NSTemporaryDirectory()]
        return roots.contains { path == $0 || path.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
    }

    /// The word itself and what follows an option letter, `=`, `@`, `:` or `,` (`-ofile`, `--output=file`, `@file`).
    private static func candidates(of word: String) -> [String] {
        var result: [String] = []
        var plain = Substring(word)
        while plain.hasPrefix("-") { plain = plain.dropFirst() }
        result.append(String(plain))
        if word.hasPrefix("-"), !word.hasPrefix("--"), word.count > 2 { result.append(String(word.dropFirst(2))) }
        for piece in plain.split(whereSeparator: { "=@:,".contains($0) }) where piece.count < plain.count {
            result.append(String(piece))
        }
        return result
    }
}

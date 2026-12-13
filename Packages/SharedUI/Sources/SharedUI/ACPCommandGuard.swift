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

    struct Word {
        var text = ""
        /// The shell would change the word before use (`$`, a glob, `{a,b}`, a leading `~`, a substitution).
        var dynamic = false
        /// Besides the glob characters, something else changes it (a variable, a substitution, `~`, braces).
        var expands = false
        /// It has glob characters (`*`, `?`, `[`).
        var glob = false
        /// The commands inside `$( … )` and backticks: they run, so each is looked at as a command of its own.
        var substitutions: [String] = []
    }

    struct Simple {
        var words: [Word] = []
        var redirects: [Word] = []
        /// The operator before and after the command (`;`, `&&`, `||`, `|`, `&`): whether a `cd` in it really happens.
        var before = ";"
        var after = ";"
    }

    struct Reading {
        var commands: [Simple] = []
        /// A construct the reader does not follow (a group, a subshell, an unclosed quote).
        var opaque = false
    }

    static func check(_ command: String, visibility: AgentStepVisibility) -> ACPWriteCheck {
        ACPCommandGuard(visibility: visibility).check(command, depth: 0)
    }

    // MARK: Reading

    // swiftlint:disable cyclomatic_complexity
    /// The text inside `( … )` that starts at `start` (just after the opening bracket), and the place of the closing
    /// one. Quotes are skipped, and so is the text of a heredoc (it may hold any bracket or quote).
    static func parenthesized(_ characters: [Character], from start: Int) -> (inner: String, end: Int)? {
        var depth = 1
        var index = start
        var inner = ""
        var heredoc: String?
        func copyQuoted(_ open: Character) {
            inner.append(open)
            index += 1
            while index < characters.count, characters[index] != open {
                if open == "\"", characters[index] == "\\", index + 1 < characters.count {
                    inner.append(characters[index])
                    index += 1
                }
                inner.append(characters[index])
                index += 1
            }
            if index < characters.count {
                inner.append(open)
                index += 1
            }
        }
        while index < characters.count {
            let character = characters[index]
            if character == "\\", index + 1 < characters.count {
                inner.append(character)
                inner.append(characters[index + 1])
                index += 2
            } else if character == "'" || character == "\"" {
                copyQuoted(character)
            } else if isHeredocStart(characters, index) {
                inner += "<<"
                index += 2
                if index < characters.count, characters[index] == "-" {
                    inner.append("-")
                    index += 1
                }
                while index < characters.count, characters[index] == " " {
                    inner.append(" ")
                    index += 1
                }
                var delimiter = ""
                while index < characters.count, !" \t\n;|&<>()".contains(characters[index]) {
                    inner.append(characters[index])
                    if !"'\"\\".contains(characters[index]) { delimiter.append(characters[index]) }
                    index += 1
                }
                heredoc = delimiter
            } else if character == "\n", let delimiter = heredoc {
                inner.append("\n")
                index += 1
                while index < characters.count {
                    var line = ""
                    while index < characters.count, characters[index] != "\n" {
                        line.append(characters[index])
                        index += 1
                    }
                    inner += line
                    if index < characters.count {
                        inner.append("\n")
                        index += 1
                    }
                    if line.trimmingCharacters(in: .whitespaces) == delimiter { break }
                }
                heredoc = nil
            } else {
                if character == "(" { depth += 1 }
                if character == ")" {
                    depth -= 1
                    if depth == 0 { return (inner, index) }
                }
                inner.append(character)
                index += 1
            }
        }
        return nil
    }
    // swiftlint:enable cyclomatic_complexity

    private static func isHeredocStart(_ characters: [Character], _ index: Int) -> Bool {
        characters[index] == "<" && index + 2 < characters.count && characters[index + 1] == "<"
            && characters[index + 2] != "<"
    }

    /// The text between backticks that start at `start` (just after the first one), and the place of the second.
    static func backticked(_ characters: [Character], from start: Int) -> (inner: String, end: Int)? {
        var index = start
        var inner = ""
        while index < characters.count {
            if characters[index] == "\\", index + 1 < characters.count {
                inner.append(characters[index + 1])
                index += 2
            } else if characters[index] == "`" {
                return (inner, index)
            } else {
                inner.append(characters[index])
                index += 1
            }
        }
        return nil
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    func read(_ text: String) -> Reading {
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
        func endCommand(_ separator: String = ";") {
            endWord()
            redirectNext = false
            current.after = separator
            if !current.words.isEmpty || !current.redirects.isEmpty { reading.commands.append(current) }
            current = Simple()
            current.before = separator
        }
        func peek(_ offset: Int = 1) -> Character? {
            index + offset < characters.count ? characters[index + offset] : nil
        }
        /// `$(`, `${` and `$name` at `index`; the substitution is a command of its own.
        func dollar() {
            word.dynamic = true
            word.expands = true
            hasWord = true
            if peek() == "(" {
                guard let found = Self.parenthesized(characters, from: index + 2) else {
                    reading.opaque = true
                    word.text.append("$")
                    return
                }
                word.substitutions.append(found.inner)
                word.text += "$(" + found.inner + ")"
                index = found.end
            } else {
                word.text.append("$")
            }
        }
        func backtick() {
            word.dynamic = true
            word.expands = true
            hasWord = true
            guard let found = Self.backticked(characters, from: index + 1) else {
                reading.opaque = true
                word.text.append("`")
                return
            }
            word.substitutions.append(found.inner)
            word.text += "`" + found.inner + "`"
            index = found.end
        }

        while index < characters.count {
            let character = characters[index]
            if let open = quote {
                if character == open {
                    quote = nil
                } else if open == "\"", character == "\\", let next = peek(), "\"\\$`".contains(next) {
                    word.text.append(next)
                    index += 1
                } else if open == "\"", character == "$" {
                    dollar()
                } else if open == "\"", character == "`" {
                    backtick()
                } else {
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
                    let double = peek() == "&"
                    if double { index += 1 }
                    endCommand(double ? "&&" : "&")
                }
            case "|":
                let double = peek() == "|" || peek() == "&"
                let separator = peek() == "|" ? "||" : "|"
                if double { index += 1 }
                endCommand(separator)
            case "(", ")":
                reading.opaque = true
            case "{", "}":
                if !hasWord, peek() == " " || peek() == "\n" || peek() == nil { reading.opaque = true }
                word.text.append(character)
                word.dynamic = true
                word.expands = true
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
                if hasWord, word.text.allSatisfy(\.isNumber) {
                    word = Word()
                    hasWord = false
                } else {
                    endWord()
                }
                if peek() == ">" || peek() == "|" { index += 1 }
                if peek() == "&", let target = peek(2), target.isNumber || target == "-" {
                    // `2>&1`: no file.
                    index += 2
                } else {
                    redirectNext = true
                }
            case "`":
                backtick()
            case "$":
                dollar()
            case "*", "?", "[", "]":
                word.dynamic = true
                word.glob = true
                word.text.append(character)
                hasWord = true
            case "~":
                if !hasWord {
                    word.dynamic = true
                    word.expands = true
                }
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

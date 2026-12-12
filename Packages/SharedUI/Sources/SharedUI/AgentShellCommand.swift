import Foundation

/// A very small reader of shell command lines: words, quotes, the operators that join commands, and whether the line
/// does something this reader does not follow (substitution, redirection into a file, a background job).
struct ShellCommand {
    struct Command {
        var words: [String]
        /// The command follows a `|`.
        var isPiped: Bool

        /// The program, without the folder and without the assignments of environment variables before it.
        var program: String? {
            guard let word = words.first(where: { !Self.isAssignment($0) }), !word.contains("/") else { return nil }
            let name = AgentStepDescriber.basename(word)
            guard let first = name.unicodeScalars.first, CharacterSet.alphanumerics.contains(first) else { return nil }
            return String(name.prefix(40))
        }

        var isChangeDirectory: Bool { words.first == "cd" }

        /// `VAR=value program`: the variable may change what the program does.
        var hasAssignment: Bool { words.first.map(Self.isAssignment) ?? false }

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
                var duplicates = false
                if character == ">", cursor < characters.count, characters[cursor] == ">" { cursor += 1 }
                if cursor < characters.count, characters[cursor] == "&" {
                    duplicates = true
                    cursor += 1
                }
                while cursor < characters.count, characters[cursor] == " " { cursor += 1 }
                while cursor < characters.count, !" \t\n;|&<>".contains(characters[cursor]) {
                    target.append(characters[cursor])
                    cursor += 1
                }
                // `2>/dev/null`, `2>&1`, `>&2`: nothing is written to a file.
                let harmless =
                    character == ">"
                    && (duplicates ? (target == "1" || target == "2") : target == "/dev/null")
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

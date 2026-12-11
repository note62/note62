import Foundation

/// What the user typed into the vault search (docs/09): words and `"quoted phrases"` for the full text, and the
/// operators `tag:` and `path:` that narrow the notes.
public struct SearchQuery: Equatable, Sendable {
    /// What goes to the full text index (words and phrases without the operators).
    public var text: String
    /// `tag:project` (without the `#`); every tag must be on the note.
    public var tags: [String]
    /// `path:Projects/Garden`: the note lies in this folder or below it (a part of the path also matches).
    public var paths: [String]
    /// The quoted phrases of ``text``.
    public var phrases: [String]
    /// The plain words of ``text``.
    public var words: [String]

    public var isEmpty: Bool { text.isEmpty && tags.isEmpty && paths.isEmpty }

    public init(_ input: String) {
        var plain: [String] = []
        var tags: [String] = []
        var paths: [String] = []
        var phrases: [String] = []
        var words: [String] = []
        for token in Self.tokens(input) {
            if token.quoted {
                plain.append("\"" + token.value + "\"")
                phrases.append(token.value)
                continue
            }
            let lower = token.value.lowercased()
            if lower.hasPrefix("tag:"), token.value.count > 4 {
                tags.append(String(token.value.dropFirst(4)).trimmingCharacters(in: CharacterSet(charactersIn: "#")))
            } else if lower.hasPrefix("path:"), token.value.count > 5 {
                paths.append(String(token.value.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "/")))
            } else {
                plain.append(token.value)
                words.append(token.value)
            }
        }
        self.text = plain.joined(separator: " ")
        self.tags = tags.filter { !$0.isEmpty }
        self.paths = paths.filter { !$0.isEmpty }
        self.phrases = phrases
        self.words = words
    }

    private struct Token {
        var value: String
        var quoted: Bool
    }

    /// Splits at spaces; a quoted part (also after `path:"My folder"`) stays together.
    private static func tokens(_ input: String) -> [Token] {
        var result: [Token] = []
        var current = ""
        var inQuotes = false
        // The token starts with a quote: a phrase, whatever it contains. `path:"My folder"` starts with the operator.
        var startsQuoted = false
        func flush() {
            if !current.isEmpty { result.append(Token(value: current, quoted: startsQuoted)) }
            current = ""
            startsQuoted = false
        }
        for character in input {
            if character == "\"" {
                if !inQuotes && current.isEmpty { startsQuoted = true }
                inQuotes.toggle()
            } else if character.isWhitespace && !inQuotes {
                flush()
            } else {
                current.append(character)
            }
        }
        flush()
        return result
    }
}

/// Finds the line of a note where a search matched, to open the note there.
public enum LineLocator {
    /// The 0-based line with the most of the words of the query (phrases count as one word); the first such
    /// line when several are equal. Case and diacritics do not matter. `nil` when no line matches.
    public static func firstLine(matching query: SearchQuery, in text: String) -> Int? {
        let needles = (query.phrases + query.words).map(FuzzyMatcher.fold).filter { !$0.isEmpty }
        guard !needles.isEmpty else { return nil }
        var best: (line: Int, count: Int)?
        // Lines are split at LF only, like MarkdownKit and the editor count them.
        for (index, bytes) in text.utf8.split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            let folded = FuzzyMatcher.fold(String(Substring(bytes)))
            let count = needles.filter { folded.contains($0) }.count
            if count > (best?.count ?? 0) {
                best = (index, count)
                if count == needles.count { break }
            }
        }
        return best?.line
    }
}

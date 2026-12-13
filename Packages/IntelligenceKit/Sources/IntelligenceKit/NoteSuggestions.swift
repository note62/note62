import Foundation
import MarkdownKit

/// Checks the tags the model suggests. The answer of a model is untrusted text: only what is a valid tag of the
/// note format (docs/02) survives, without duplicates and in a small number. Nothing of it is ever run.
enum TagSuggestions {
    /// How many tags one action adds to a note.
    static let maxSuggested = 5
    /// The longest tag (in characters).
    static let maxLength = 40
    /// How many known tags of the vault are shown to the model, and how many characters they may take together
    /// (the context window of the model of the device is small).
    static let maxKnown = 100
    static let maxKnownCharacters = 1_200

    /// The tags of the answer, valid, new for the note and without duplicates.
    ///
    /// - Parameters:
    ///   - known: the tags the vault uses already. A suggestion that matches one (case does not matter) takes its
    ///     spelling, so the vault does not grow a second form of the same tag.
    ///   - present: the tags the note has already (any case); they are not suggested again.
    static func parse(_ answer: String, known: [String], present: Set<String>) -> [String] {
        let spellings = Dictionary(
            known.compactMap { name in normalized(name).map { ($0.lowercased(), $0) } },
            uniquingKeysWith: { first, _ in first })
        var seen = Set(present.map { $0.precomposedStringWithCanonicalMapping.lowercased() })
        var result: [String] = []
        for word in candidates(in: answer) {
            guard let tag = normalized(word) else { continue }
            let key = tag.lowercased()
            guard seen.insert(key).inserted else { continue }
            result.append(spellings[key] ?? tag)
            if result.count == maxSuggested { break }
        }
        return result
    }

    /// The tags to show the model: the known ones that are valid, cut to the limits (the order is kept, so the
    /// caller puts the most used first).
    static func prompted(_ known: [String]) -> [String] {
        var result: [String] = []
        var characters = 0
        for name in known {
            guard let tag = normalized(name), !result.contains(tag) else { continue }
            characters += tag.count + 2
            if result.count == maxKnown || characters > maxKnownCharacters { break }
            result.append(tag)
        }
        return result
    }

    /// The words of an answer that could be tags: separated by line breaks, commas, semicolons or spaces, without
    /// bullets, numbering and the `#` of a tag.
    private static func candidates(in answer: String) -> [String] {
        var words: [String] = []
        for line in answer.split(whereSeparator: \.isNewline) {
            for part in line.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace }) {
                var word = String(part).trimmingCharacters(in: CharacterSet(charactersIn: "\"'`*.•–—()[]"))
                if word.hasPrefix("#") { word.removeFirst() }
                if word.isEmpty || word == "-" || word.allSatisfy({ $0.isNumber || $0 == "." || $0 == ")" }) {
                    continue
                }
                words.append(word)
            }
        }
        return words
    }

    /// The tag in NFC when it is valid, else `nil`. The rules are those of the inline tags of `MarkdownKit`: it
    /// starts with a letter, goes on with letters, digits, `-`, `_` and `/`, and is not a color (`#ff0000`).
    static func normalized(_ word: String) -> String? {
        let tag = word.precomposedStringWithCanonicalMapping
        guard !tag.isEmpty, tag.count <= maxLength, tag.unicodeScalars.first?.properties.isAlphabetic == true,
            tag.unicodeScalars.allSatisfy(isTagScalar),
            !tag.hasSuffix("/"), !tag.contains("//"), !isHexColor(tag)
        else { return nil }
        return tag
    }

    private static func isTagScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber: return true
        default: return scalar.properties.isAlphabetic || scalar == "-" || scalar == "_" || scalar == "/"
        }
    }

    private static func isHexColor(_ tag: String) -> Bool {
        let scalars = Array(tag.unicodeScalars)
        guard [3, 4, 6, 8].contains(scalars.count) else { return false }
        var hasDigit = false
        for scalar in scalars {
            switch scalar.value {
            case 48...57: hasDigit = true
            case 65...70, 97...102: break
            default: return false
            }
        }
        return hasDigit
    }

    /// Every tag the note has: those of the front matter and those in the text.
    static func present(in note: String) -> Set<String> {
        let document = MarkdownDocument(note)
        return Set(document.tags.map(\.name) + (document.frontmatter?.tags ?? []))
    }
}

/// Checks the title the model suggests and makes a file name of it.
enum TitleSuggestions {
    /// The longest name (in characters), well under the limit of the file systems.
    static let maxLength = 80
    /// The highest number added to a name that is taken (`Name 2`, `Name 3`, ...).
    static let maxNumber = 99

    /// Characters that do not work in links or on other systems. The same set as the one that names new notes in
    /// `SharedUI`, so a suggested name is one the app would write itself.
    private static let forbidden = CharacterSet(charactersIn: "[]#^|\\/:*?\"<>").union(.controlCharacters)

    /// The name for the note, without `.md`, valid and different from every name in `existing` (the notes of the
    /// folder; case and Unicode form do not matter, as on the usual file systems).
    ///
    /// - Parameters:
    ///   - current: the name of the note now (without `.md`): the same name again is no suggestion.
    ///   - existing: the names of the other notes where the note lives.
    static func fileName(from answer: String, current: String, existing: Set<String>) throws -> String {
        let base = clean(answer)
        guard !base.isEmpty else { throw QuickActionError.emptyAnswer }
        let currentKey = key(current)
        guard base != current else { throw QuickActionError.noChange }
        let taken = Set(existing.map(key)).subtracting([currentKey])
        // The same name in another case is a rename of its own, not a collision with the note itself.
        if !taken.contains(key(base)) { return base }
        for number in 2...maxNumber {
            let numbered = limited(base, reserving: " \(number)") + " \(number)"
            if !taken.contains(key(numbered)) { return numbered }
        }
        throw QuickActionError.titleTaken
    }

    /// The name of the note at a vault-relative path: the file name without `.md`.
    static func name(ofNoteAt path: String) -> String {
        let file = path.split(separator: "/").last.map(String.init) ?? path
        return file.lowercased().hasSuffix(".md") ? String(file.dropLast(3)) : file
    }

    private static func key(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The first line of the answer as a name: without Markdown, quotes, an extension and forbidden characters.
    static func clean(_ answer: String) -> String {
        guard
            var line = answer.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) })
                .first(where: { !$0.isEmpty })
        else { return "" }
        while line.hasPrefix("#") { line.removeFirst() }
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t\"'`*_“”‘’«»"))
        if line.lowercased().hasSuffix(".md") { line.removeLast(3) }
        // A tab is a separator before it is a control character.
        let spaced = line.unicodeScalars.map { $0 == "\t" ? " " : $0 }
        let scalars = spaced.filter { !forbidden.contains($0) && $0 != "`" }
        var name = String(String.UnicodeScalarView(scalars)).precomposedStringWithCanonicalMapping
        name = name.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        while name.hasPrefix(".") { name.removeFirst() }
        while name.hasSuffix(".") || name.hasSuffix(" ") { name.removeLast() }
        return limited(name, reserving: "")
    }

    /// At most `maxLength` characters including `suffix`, cut at a space when there is one in the last third.
    private static func limited(_ name: String, reserving suffix: String) -> String {
        let room = maxLength - suffix.count
        guard name.count > room else { return name }
        let cut = String(name.prefix(room))
        if let space = cut.lastIndex(of: " "), cut.distance(from: cut.startIndex, to: space) > room * 2 / 3 {
            return String(cut[..<space]).trimmingCharacters(in: .whitespaces)
        }
        return cut.trimmingCharacters(in: .whitespaces)
    }
}

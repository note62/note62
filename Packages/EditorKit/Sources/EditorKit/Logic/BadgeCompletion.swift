import Foundation

/// The suggestions of a badge typed by hand, `[text]{` + color (docs/03, "Štítek (badge)"). This is the part that
/// needs no UI; only the line of the caret is read, so typing stays fast in a long note.
public enum BadgeCompletion {
    /// `[text]{` with what was typed behind the brace, at the end of the text before the caret.
    private static let pattern = try? NSRegularExpression(pattern: #"\[([^\[\]]*)\]\{([^{}]*)$"#)

    /// The names a color is typed by, without diacritics (the Czech ones as `badge.*` has them).
    private static let czechNames: [BadgeColor: String] = [
        .gray: "seda", .blue: "modra", .green: "zelena", .yellow: "zluta", .orange: "oranzova", .red: "cervena",
        .purple: "fialova",
    ]

    /// The completion of the braces the caret is in, `nil` anywhere else. The caller does not ask in code or
    /// frontmatter, and asks the syntax whether the brackets are something else (a link, a callout marker).
    public static func context(in text: NSString, caret: Int) -> LinkCompletionContext? {
        guard caret >= 0, caret <= text.length, let pattern else { return nil }
        let line = text.lineParts(at: caret).content
        guard caret >= line.location, caret <= NSMaxRange(line) else { return nil }
        let before =
            text.substring(
                with: NSRange(location: line.location, length: caret - line.location)) as NSString
        // The `{` is near the end of the text before the caret: no need to run the pattern without one.
        guard before.range(of: "]{").location != NSNotFound,
            let match = pattern.firstMatch(in: before as String, range: NSRange(location: 0, length: before.length)),
            !before.substring(with: match.range(at: 1)).allSatisfy(\.isWhitespace),
            isBadgeStart(before.substring(to: match.range.location), text: before.substring(with: match.range(at: 1)))
        else { return nil }
        let query = before.substring(with: match.range(at: 2))
        guard !colors(matching: query).isEmpty else { return nil }

        // What is left of the braces behind the caret is replaced too, but only when they are closed right there.
        let rest = text.substring(with: NSRange(location: caret, length: NSMaxRange(line) - caret))
        // Only the rest of the word the caret is in: a class that starts behind the caret is kept.
        let word = rest.prefix { $0.isLetter }
        let tail = rest.dropFirst(word.count)
        var end = caret
        if tail.hasPrefix("}") {
            // A whole badge is written already: Return keeps its usual meaning.
            guard !isComplete(query + word), word.isEmpty || !colors(matching: query + word).isEmpty else {
                return nil
            }
            end += word.utf16.count + 1
        } else if let close = tail.firstIndex(of: "}"), !tail[..<close].contains("{") {
            // The braces hold more than a color: nothing of it is overwritten.
            return nil
        }
        let start = caret - (query as NSString).length
        return LinkCompletionContext(
            stage: .badge, isEmbed: false, query: query, range: NSRange(location: start, length: end - start),
            trailing: .open)
    }

    /// Not escaped, not an image, not the second brackets of `[a][b]`, not the argument of `\command[…]{`, not the
    /// marker of a callout (its braces take the callout classes).
    private static func isBadgeStart(_ preceding: String, text: String) -> Bool {
        if let last = preceding.last, "\\!]".contains(last) { return false }
        let quoted = preceding.range(of: #"^[ \t>*+\-0-9.)]*>[ \t]*$"#, options: .regularExpression) != nil
        if text.hasPrefix("!"), quoted { return false }
        return preceding.range(of: #"\\[A-Za-z]+$"#, options: .regularExpression) == nil
    }

    private static func isComplete(_ braces: String) -> Bool {
        let words = braces.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard words.first == ".badge", words.count <= 2 else { return false }
        return words.count == 1 || BadgeColor.allCases.contains { words[1] == ".\($0.rawValue)" }
    }

    /// The colors that fit what was typed in the braces: all of them while it can still become `.badge`, then those
    /// whose English or Czech name starts with it.
    static func colors(matching query: String) -> [BadgeColor] {
        var typed = Substring(query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil))
        typed = typed.drop(while: \.isWhitespace)
        if ".badge".hasPrefix(typed) || "badge".hasPrefix(typed) { return BadgeColor.allCases }
        for name in [".badge", "badge"] where typed.hasPrefix(name) {
            let behind = typed.dropFirst(name.count)
            // `.badgex` is another class, not a badge with a color.
            guard behind.first.map({ $0.isWhitespace || $0 == "." }) == true else { return [] }
            typed = behind.drop(while: \.isWhitespace)
        }
        if typed.first == "." { typed = typed.dropFirst() }
        return BadgeColor.allCases.filter {
            typed.isEmpty || $0.rawValue.hasPrefix(typed) || czechNames[$0]?.hasPrefix(typed) == true
        }
    }

    /// The rows of the list: the colors, drawn as their chips.
    static func suggestions(query: String, bundle: Bundle = .module) -> [LinkSuggestion] {
        colors(matching: query).map { color in
            LinkSuggestion(
                kind: .badgeColor,
                title: bundle.localizedString(forKey: "badge.\(color.rawValue)", value: nil, table: nil),
                insertText: color.rawValue)
        }
    }
}

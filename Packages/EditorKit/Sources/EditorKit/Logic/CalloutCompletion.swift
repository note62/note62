import Foundation
import IconKit
import MarkdownKit

/// The suggestions of the classes of a callout, `> [!tip]{.` + color or icon (docs/03, "Našeptávání"). They share
/// the list and the keys of the other suggestions; this is the part that needs no UI.
public enum CalloutCompletion {
    /// The caret behind the `.` of a class in the braces of the first line of a callout (the quote markers and list
    /// markers before `[!` do not matter, but there must be a `>`): `> [!tip]{.bl‸`.
    private static let pattern = try? NSRegularExpression(
        pattern: #"^[ \t>*+\-0-9.)]*>[ \t]*\[![^\]\n]+\]\{([^{}\n]*)\.([a-z0-9-]*)$"#)

    /// The completion of a class the caret is in, `nil` anywhere else. The caller does not ask in code or
    /// frontmatter.
    public static func context(in text: NSString, caret: Int) -> LinkCompletionContext? {
        guard caret >= 0, caret <= text.length, let pattern else { return nil }
        let parts = text.lineParts(at: caret)
        guard caret >= parts.content.location, caret <= NSMaxRange(parts.content) else { return nil }
        let before = text.substring(
            with: NSRange(location: parts.content.location, length: caret - parts.content.location))
        guard
            let match = pattern.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length))
        else { return nil }
        // `> text` and then `> [!tip]{.` is no callout (the quote started on the line before).
        guard CalloutCommands.startsQuote(in: text, line: parts.content, markerAt: markerOffset(in: before)) else {
            return nil
        }
        let query = (before as NSString).substring(with: match.range(at: 2))
        let queryLength = (query as NSString).length
        // The rest of the class behind the caret is replaced too.
        var end = caret
        while end < text.length, let scalar = Unicode.Scalar(text.character(at: end)), isClassCharacter(scalar) {
            end += 1
        }
        return LinkCompletionContext(
            stage: .calloutClass, isEmbed: false, query: query,
            range: NSRange(location: caret - queryLength, length: queryLength + end - caret), trailing: .open)
    }

    /// Where `[!` starts in the text of the line before the caret.
    private static func markerOffset(in before: String) -> Int {
        (before as NSString).range(of: "[!").location
    }

    private static func isClassCharacter(_ scalar: Unicode.Scalar) -> Bool {
        (scalar.value >= 0x61 && scalar.value <= 0x7A) || (scalar.value >= 0x30 && scalar.value <= 0x39)
            || scalar == "-"
    }

    /// The colors and the icons that start with `query` (then those that contain it), colors first. Whatever the
    /// braces hold already is not offered again: one color and one icon at most. `written` is the text of the
    /// braces before the class that is typed.
    public static func suggestions(query: String, written: String = "") -> [LinkSuggestion] {
        let used = Set(written.split(whereSeparator: { $0 == "." || $0 == " " || $0 == "\t" }).map(String.init))
        let hasColor = !used.isDisjoint(with: CalloutVocabulary.colors)
        let hasIcon = !used.isDisjoint(with: CalloutVocabulary.icons)
        var candidates: [LinkSuggestion] = []
        if !hasColor {
            // The colors are those of a badge, drawn as its chip in the list.
            candidates += CalloutVocabulary.colors.map {
                LinkSuggestion(
                    kind: .badgeColor,
                    title: Bundle.module.localizedString(forKey: "badge.\($0)", value: nil, table: nil),
                    insertText: $0)
            }
        }
        if !hasIcon {
            // The names of the icons are shown as they are written (the preview has the drawings, the list has none).
            candidates += CalloutVocabulary.icons.map { LinkSuggestion(kind: .calloutClass, title: $0) }
        }
        guard !query.isEmpty else { return Array(candidates.prefix(TokenCompletion.limit)) }
        let starts = candidates.filter { $0.insertText.hasPrefix(query) }
        let contains = candidates.filter { !$0.insertText.hasPrefix(query) && $0.insertText.contains(query) }
        return Array((starts + contains).prefix(TokenCompletion.limit))
    }

    /// The text of the braces before the class the caret is in (to leave out what is written already).
    static func written(in text: NSString, caret: Int) -> String {
        guard let pattern else { return "" }
        let parts = text.lineParts(at: caret)
        let before = text.substring(
            with: NSRange(location: parts.content.location, length: max(0, caret - parts.content.location)))
        guard
            let match = pattern.firstMatch(in: before, range: NSRange(location: 0, length: (before as NSString).length))
        else { return "" }
        return (before as NSString).substring(with: match.range(at: 1))
    }
}

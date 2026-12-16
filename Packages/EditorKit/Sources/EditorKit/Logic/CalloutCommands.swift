import Foundation
import MarkdownKit

/// The marker of a callout in the text, `[!name]{.red.home}+` (docs/02), with what it says now.
public struct CalloutSpan: Equatable, Sendable {
    /// The `[!name]` (UTF-16 range in the text).
    public var nameRange: NSRange
    /// The `{…}` with the braces, `nil` when the marker has none.
    public var attributesRange: NSRange?
    /// The whole marker up to the fold sign (included).
    public var range: NSRange
    /// The name, trimmed.
    public var name: String
    /// The color the callout has now: the written one, else the default of its type.
    public var color: String
    /// The icon it has now (`nil`: none).
    public var icon: String?
    /// The color the braces name; `nil` when they name none (the default of the type applies).
    var explicitColor: String?
    /// The classes of the braces that are neither a color nor an icon (kept by every change).
    var otherClasses: [String]
    /// The words of the braces that are no classes (no leading dot), kept as they are.
    var otherWords: [String]
    /// The name is a built-in type or an alias.
    var canonicalType: String
    var isKnownType: Bool
}

/// Choosing the color and the icon of a callout: rewrites the braces after the name and nothing else (docs/03).
/// Pure functions over the text, like ``BadgeCommands``.
public enum CalloutCommands {
    /// A `>` line is the first line of a callout only when the line before it does not continue the same quote: the
    /// line before has fewer `>` (or none). `> text` and then `> [!tip]` is one quote, not a callout.
    static func startsQuote(in text: NSString, line: NSRange, markerAt offset: Int) -> Bool {
        guard line.location > 0 else { return true }
        let prefix = text.substring(with: NSRange(location: line.location, length: offset))
        // A list marker of this line opens a new item, so a quote after it is new whatever the line before says
        // (`1. > [!note]` and `2. > [!tip]` are two callouts).
        if opensItemBeforeQuote(prefix) { return true }
        let depth = prefix.filter { $0 == ">" }.count
        let previous = text.lineParts(at: line.location - 1).content
        var previousDepth = 0
        var index = previous.location
        while index < NSMaxRange(previous), isPrefixCharacter(text.character(at: index)) {
            if text.character(at: index) == 0x3E { previousDepth += 1 }
            index += 1
        }
        return previousDepth < depth
    }

    /// The prefix has a list marker (`-`, `*`, `+`, `1.`, `1)` followed by a space) and a `>` behind the last one.
    private static func opensItemBeforeQuote(_ prefix: String) -> Bool {
        let units = Array(prefix.utf16)
        var markerEnd = -1
        var index = 0
        while index < units.count {
            let unit = units[index]
            if [0x2A, 0x2B, 0x2D].contains(unit), index + 1 < units.count, units[index + 1] == 0x20 {
                markerEnd = index + 1
                index += 2
            } else if (0x30...0x39).contains(unit) {
                var end = index
                while end < units.count, (0x30...0x39).contains(units[end]) { end += 1 }
                if end + 1 < units.count, units[end] == 0x2E || units[end] == 0x29, units[end + 1] == 0x20 {
                    markerEnd = end + 1
                    index = end + 2
                } else {
                    index = end
                }
            } else {
                index += 1
            }
        }
        return markerEnd >= 0 && units[(markerEnd + 1)...].contains(0x3E)
    }

    /// What can stand before the text of a line in a quote or a list: spaces, `>`, bullets, numbers (`- > text`).
    private static func isPrefixCharacter(_ unit: unichar) -> Bool {
        [0x20, 0x09, 0x3E, 0x2A, 0x2B, 0x2D, 0x2E, 0x29].contains(unit) || (0x30...0x39).contains(unit)
    }

    private struct ParsedClasses {
        var color: String?
        var icon: String?
        var others: [String]
        /// the words of the braces that are no classes
        var words: [String]
    }

    /// A `>` (after any quote and list markers) and then `[!name]`, the braces and the fold sign; a space or the
    /// line end follows. Only the first line of a callout starts like this.
    private static let pattern = try? NSRegularExpression(
        pattern: #"^[ \t>*+\-0-9.)]*>[ \t]*(\[!([^\]\n]*)\])(\{([^{}\n]*)\})?([+-])?(?=[ \t]|$)"#)

    /// The marker of the callout with `location` in it (also at its start or its end), `nil` when there is none.
    public static func span(in text: NSString, at location: Int) -> CalloutSpan? {
        guard location >= 0, location <= text.length, let pattern else { return nil }
        let line = text.lineParts(at: location).content
        let content = text.substring(with: line)
        guard
            let match = pattern.firstMatch(
                in: content, range: NSRange(location: 0, length: (content as NSString).length))
        else { return nil }
        let name = CalloutVocabulary.trimmed((content as NSString).substring(with: match.range(at: 2)))
        guard !name.isEmpty, startsQuote(in: text, line: line, markerAt: match.range(at: 1).location) else {
            return nil
        }
        let nameRange = shifted(match.range(at: 1), by: line.location)
        let attributes =
            match.range(at: 3).location == NSNotFound ? nil : shifted(match.range(at: 3), by: line.location)
        let end =
            match.range(at: 5).location == NSNotFound
            ? (attributes ?? nameRange) : shifted(match.range(at: 5), by: line.location)
        let range = NSRange(location: nameRange.location, length: NSMaxRange(end) - nameRange.location)
        guard location >= range.location, location <= NSMaxRange(range) else { return nil }
        let written =
            match.range(at: 4).location == NSNotFound ? nil : (content as NSString).substring(with: match.range(at: 4))
        let parsed = parse(written ?? "")
        let (canonical, isKnown) = Callout.resolve(name)
        let style = Callout.style(
            canonical: canonical, isKnown: isKnown,
            attributes: written.map { Callout.Attributes($0) })
        return CalloutSpan(
            nameRange: nameRange, attributesRange: attributes, range: range, name: name, color: style.color,
            icon: style.icon, explicitColor: parsed.color, otherClasses: parsed.others, otherWords: parsed.words,
            canonicalType: canonical,
            isKnownType: isKnown)
    }

    private static func shifted(_ range: NSRange, by offset: Int) -> NSRange {
        NSRange(location: range.location + offset, length: range.length)
    }

    /// The first color, the first icon and the other classes of the braces (as `Callout.Attributes` reads them).
    private static func parse(_ written: String) -> ParsedClasses {
        var color: String?
        var icon: String?
        var others: [String] = []
        var words: [String] = []
        for word in written.split(whereSeparator: { $0 == " " || $0 == "\t" }) {
            // A word without the leading dot is no class (`#id`, `foo`): it stays as it is.
            guard word.hasPrefix(".") else {
                words.append(String(word))
                continue
            }
            for name in word.split(separator: ".").map(String.init) {
                if color == nil, CalloutVocabulary.colors.contains(name) {
                    color = name
                } else if icon == nil, CalloutVocabulary.icons.contains(name) {
                    icon = name
                } else if !CalloutVocabulary.colors.contains(name), !CalloutVocabulary.icons.contains(name) {
                    // a second color or icon is ignored (the first of each wins) and goes away with the change
                    others.append(name)
                }
            }
        }
        return ParsedClasses(color: color, icon: icon, others: others, words: words)
    }

    /// The braces for a color and an icon: `{.red.home}`; other classes stay behind them.
    private static func braces(color: String?, icon: String?, for span: CalloutSpan) -> String {
        let classes = ((color.map { [$0] } ?? []) + (icon.map { [$0] } ?? []) + span.otherClasses).map { "." + $0 }
        return "{" + ([classes.joined()].filter { !$0.isEmpty } + span.otherWords).joined(separator: " ") + "}"
    }

    private static func edit(_ span: CalloutSpan, replacing replacement: String) -> TextEdit {
        let range = span.attributesRange ?? NSRange(location: NSMaxRange(span.nameRange), length: 0)
        let end = range.location + (replacement as NSString).length
        // The caret goes to the end of the marker's braces: the text of the callout is written next.
        return TextEdit(range: range, replacement: replacement, selection: NSRange(location: end, length: 0))
    }

    /// The callout in another color. A built-in type without braces keeps its default icon, now written in the
    /// braces (with braces the icon is only the one they name).
    /// `nil` when it already has that color: nothing is written then.
    public static func setColor(_ span: CalloutSpan, to color: String) -> TextEdit? {
        guard color != span.color else { return nil }
        return edit(span, replacing: braces(color: color, icon: span.icon, for: span))
    }

    /// The callout with another icon, or with none (`nil`). A color that is not written stays the default one.
    /// `nil` when it has that icon already.
    public static func setIcon(_ span: CalloutSpan, to icon: String?) -> TextEdit? {
        guard icon != span.icon else { return nil }
        return edit(span, replacing: braces(color: span.explicitColor, icon: icon, for: span))
    }
}

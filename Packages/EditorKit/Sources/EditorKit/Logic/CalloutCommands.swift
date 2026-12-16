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
    /// The name is a built-in type or an alias.
    var canonicalType: String
    var isKnownType: Bool
}

/// Choosing the color and the icon of a callout: rewrites the braces after the name and nothing else (docs/03).
/// Pure functions over the text, like ``BadgeCommands``.
public enum CalloutCommands {
    private struct ParsedClasses {
        var color: String?
        var icon: String?
        var others: [String]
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
        let name = (content as NSString).substring(with: match.range(at: 2)).trimmingCharacters(
            in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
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
            icon: style.icon, explicitColor: parsed.color, otherClasses: parsed.others, canonicalType: canonical,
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
        for word in written.split(whereSeparator: { $0 == " " || $0 == "\t" }) where word.hasPrefix(".") {
            for name in word.split(separator: ".").map(String.init) {
                if color == nil, CalloutVocabulary.colors.contains(name) {
                    color = name
                } else if icon == nil, CalloutVocabulary.icons.contains(name) {
                    icon = name
                } else {
                    others.append(name)
                }
            }
        }
        return ParsedClasses(color: color, icon: icon, others: others)
    }

    /// The braces for a color and an icon: `{.red.home}`; other classes stay behind them.
    private static func braces(color: String?, icon: String?, others: [String]) -> String {
        "{" + ((color.map { [$0] } ?? []) + (icon.map { [$0] } ?? []) + others).map { "." + $0 }.joined() + "}"
    }

    private static func edit(_ span: CalloutSpan, replacing replacement: String) -> TextEdit {
        let range = span.attributesRange ?? NSRange(location: NSMaxRange(span.nameRange), length: 0)
        let end = range.location + (replacement as NSString).length
        // The caret goes to the end of the marker's braces: the text of the callout is written next.
        return TextEdit(range: range, replacement: replacement, selection: NSRange(location: end, length: 0))
    }

    /// The callout in another color. A built-in type without braces keeps its default icon, now written in the
    /// braces (with braces the icon is only the one they name).
    public static func setColor(_ span: CalloutSpan, to color: String) -> TextEdit {
        edit(span, replacing: braces(color: color, icon: span.icon, others: span.otherClasses))
    }

    /// The callout with another icon, or with none (`nil`). A color that is not written stays the default one.
    public static func setIcon(_ span: CalloutSpan, to icon: String?) -> TextEdit {
        edit(span, replacing: braces(color: span.explicitColor, icon: icon, others: span.otherClasses))
    }
}

import Foundation

/// The colors of a badge, `[text]{.badge .green}` (docs/02): the class after `.badge`; without one the badge is
/// gray.
public enum BadgeColor: String, CaseIterable, Sendable, Equatable {
    case gray, blue, green, yellow, orange, red, purple
}

/// A badge the vault uses already (the same text in two colors is two of them).
public struct EditorBadge: Equatable, Sendable {
    public var text: String
    public var color: BadgeColor

    public init(text: String, color: BadgeColor) {
        self.text = text
        self.color = color
    }
}

/// A badge in the text: `[text]{.badge .color}`.
public struct BadgeSpan: Equatable, Sendable {
    /// The whole badge, brackets and attributes included.
    public var range: NSRange
    /// The text between the brackets.
    public var textRange: NSRange
    /// The attributes with the braces.
    public var attributesRange: NSRange
    /// The color it has now (gray when it names none).
    public var color: BadgeColor
}

/// Inserting a badge and changing or removing the color of one (docs/03). Pure functions over the text.
public enum BadgeCommands {
    private static let pattern = try? NSRegularExpression(pattern: #"\[([^\[\]\n]*)\]\{([^{}\n]*)\}"#)

    private static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
    }

    /// The badge with `location` in it (also at its start or its end), `nil` when there is none.
    public static func span(in text: NSString, at location: Int) -> BadgeSpan? {
        guard location >= 0, location <= text.length, let pattern else { return nil }
        let line = text.lineParts(at: location).content
        for match in pattern.matches(in: text as String, range: line) {
            guard match.range.location <= location, location <= NSMaxRange(match.range) else { continue }
            let attributes = tokens(text.substring(with: match.range(at: 2)))
            guard attributes.contains(".badge") else { continue }
            let color = attributes.compactMap { BadgeColor(rawValue: String($0.dropFirst())) }.first
            let open = match.range(at: 2).location - 1
            return BadgeSpan(
                range: match.range, textRange: match.range(at: 1),
                attributesRange: NSRange(location: open, length: NSMaxRange(match.range) - open),
                color: color ?? .gray)
        }
        return nil
    }

    /// A new badge: the selected text (one line) becomes its text, otherwise an empty one with the caret between
    /// the brackets.
    public static func insert(color: BadgeColor, in text: NSString, selection: NSRange) -> TextEdit {
        let selected = selection.length > 0 ? text.substring(with: selection) : ""
        let wrappable = !selected.isEmpty && !selected.contains { "\n[]".contains($0) }
        if wrappable {
            let badge = "[\(selected)]{.badge .\(color.rawValue)}"
            return TextEdit(
                range: selection, replacement: badge,
                selection: NSRange(location: selection.location + (badge as NSString).length, length: 0))
        }
        return TextEdit(
            range: NSRange(location: selection.location, length: 0), replacement: "[]{.badge .\(color.rawValue)}",
            selection: NSRange(location: selection.location + 1, length: 0))
    }

    /// The braces of a badge typed by hand, written whole over `range` (what follows the `{`).
    public static func complete(color: BadgeColor, over range: NSRange) -> TextEdit {
        let attributes = ".badge .\(color.rawValue)}"
        return TextEdit(
            range: range, replacement: attributes,
            selection: NSRange(location: range.location + (attributes as NSString).length, length: 0))
    }

    /// A whole badge written over `range` (the badge the vault uses already, picked in the slash menu).
    public static func badge(text: String, color: BadgeColor, over range: NSRange) -> TextEdit {
        let badge = "[\(text)]{.badge .\(color.rawValue)}"
        return TextEdit(
            range: range, replacement: badge,
            selection: NSRange(location: range.location + (badge as NSString).length, length: 0))
    }

    /// Whether "Make Badge" can wrap `selection`: some text of one line that is not inside brackets already (the
    /// text of a badge or of a link).
    public static func canWrap(in text: NSString, selection: NSRange) -> Bool {
        guard selection.location >= 0, selection.length > 0, NSMaxRange(selection) <= text.length else { return false }
        let selected = text.substring(with: selection)
        guard selected.rangeOfCharacter(from: CharacterSet(charactersIn: "\n\r\u{2028}\u{2029}[]")) == nil,
            !selected.allSatisfy(\.isWhitespace)
        else { return false }
        let line = text.lineParts(at: selection.location).content
        let before = NSRange(location: line.location, length: selection.location - line.location)
        let bracket = text.rangeOfCharacter(
            from: CharacterSet(charactersIn: "[]"), options: .backwards, range: before)
        return bracket.location == NSNotFound || text.substring(with: bracket) == "]"
    }

    /// The same badge in another color (other classes of its attributes stay).
    public static func recolor(_ span: BadgeSpan, to color: BadgeColor, in text: NSString) -> TextEdit {
        let inner = String(text.substring(with: span.attributesRange).dropFirst().dropLast())
        let kept = tokens(inner).filter { BadgeColor(rawValue: String($0.dropFirst())) == nil || !$0.hasPrefix(".") }
        let attributes = "{" + (kept + [".\(color.rawValue)"]).joined(separator: " ") + "}"
        // The caret stays at the end of the text of the badge: a badge that was just inserted is written in next.
        return TextEdit(
            range: span.attributesRange, replacement: attributes,
            selection: NSRange(location: NSMaxRange(span.textRange), length: 0))
    }

    /// The text of the badge without the brackets and the attributes; the caret goes behind it.
    public static func remove(_ span: BadgeSpan, in text: NSString) -> TextEdit {
        let inner = text.substring(with: span.textRange)
        return TextEdit(
            range: span.range, replacement: inner,
            selection: NSRange(location: span.range.location + (inner as NSString).length, length: 0))
    }
}

import Foundation
import SwiftUI
import TasksKit

/// The text of a task in the calendar, in the "No due date" column and on the cards of a board (docs/18): the inline
/// Markdown of the line as it looks in a note, but short. `[[target]]` and `[[target|label]]` are shown as the label
/// (else the target) without the brackets, a link `[text](url)` as its text; none of them is clickable.
/// `**bold**`, `*italic*`, `` `code` `` and `~~strike~~` are drawn. What is not closed stays as it was written.
public enum TaskLineMarkdown {
    /// A piece of text with one style.
    public struct Segment: Sendable, Hashable {
        public var text: String
        public var bold = false
        public var italic = false
        public var code = false
        public var strike = false

        public init(
            _ text: String, bold: Bool = false, italic: Bool = false, code: Bool = false, strike: Bool = false
        ) {
            self.text = text
            self.bold = bold
            self.italic = italic
            self.code = code
            self.strike = strike
        }
    }

    /// The text cut into pieces of one style (neighbours with the same style are merged).
    public static func segments(_ source: String) -> [Segment] {
        var result: [Segment] = []
        parse(Array(source), Segment(""), into: &result)
        var merged: [Segment] = []
        for segment in result where !segment.text.isEmpty {
            if var last = merged.last, last.hasSameStyle(as: segment) {
                last.text += segment.text
                merged[merged.count - 1] = last
            } else {
                merged.append(segment)
            }
        }
        return merged
    }

    /// The text without the markup: what the help bubble and VoiceOver say.
    public static func plain(_ source: String) -> String {
        segments(source).map(\.text).joined()
    }

    /// The text to draw in a `Text`.
    public static func attributed(_ source: String) -> AttributedString {
        var result = AttributedString()
        for segment in segments(source) {
            var piece = AttributedString(segment.text)
            var intent: InlinePresentationIntent = []
            if segment.bold { intent.insert(.stronglyEmphasized) }
            if segment.italic { intent.insert(.emphasized) }
            if segment.code { intent.insert(.code) }
            if !intent.isEmpty { piece.inlinePresentationIntent = intent }
            if segment.strike { piece.strikethroughStyle = .single }
            result.append(piece)
        }
        return result
    }

    // MARK: Parser

    private static func parse(_ chars: [Character], _ style: Segment, into out: inout [Segment]) {
        var i = 0
        var literal = ""
        func flush() {
            if !literal.isEmpty {
                var piece = style
                piece.text = literal
                out.append(piece)
                literal = ""
            }
        }
        while i < chars.count {
            let c = chars[i]
            if c == "[", i + 1 < chars.count, chars[i + 1] == "[", let end = find("]]", in: chars, from: i + 2) {
                let inner = String(chars[(i + 2)..<end])
                if !inner.isEmpty, !inner.contains("[") {
                    let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
                    let label = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
                    let shown = label.isEmpty ? parts[0].trimmingCharacters(in: .whitespaces) : label
                    if !shown.isEmpty {
                        literal += shown
                        i = end + 2
                        continue
                    }
                }
            }
            if c == "[", let close = matchingBracket(chars, from: i), close + 1 < chars.count, chars[close + 1] == "(",
                let paren = chars[(close + 2)...].firstIndex(of: ")")
            {
                flush()
                parse(Array(chars[(i + 1)..<close]), style, into: &out)
                i = paren + 1
                continue
            }
            if c == "`", let end = chars[(i + 1)...].firstIndex(of: "`"), end > i + 1 {
                flush()
                var piece = style
                piece.code = true
                piece.text = String(chars[(i + 1)..<end])
                out.append(piece)
                i = end + 1
                continue
            }
            if c == "*" || c == "~" {
                let run = runLength(chars, at: i)
                if c == "*", run >= 2, let end = closing(chars, after: i + 2) {
                    flush()
                    var inner = style
                    inner.bold = true
                    parse(Array(chars[(i + 2)..<end]), inner, into: &out)
                    i = end + 2
                    continue
                }
                if c == "~", run >= 2, let end = find("~~", in: chars, from: i + 2), end > i + 2,
                    !chars[i + 2].isWhitespace, !chars[end - 1].isWhitespace
                {
                    flush()
                    var inner = style
                    inner.strike = true
                    parse(Array(chars[(i + 2)..<end]), inner, into: &out)
                    i = end + 2
                    continue
                }
                if c == "*", run == 1, let end = singleStar(chars, after: i + 1) {
                    flush()
                    var inner = style
                    inner.italic = true
                    parse(Array(chars[(i + 1)..<end]), inner, into: &out)
                    i = end + 1
                    continue
                }
                // Not a marker: the whole run of the character is text.
                literal += String(repeating: c, count: run)
                i += run
                continue
            }
            literal.append(c)
            i += 1
        }
        flush()
    }

    private static func runLength(_ chars: [Character], at start: Int) -> Int {
        var end = start
        while end < chars.count, chars[end] == chars[start] { end += 1 }
        return end - start
    }

    private static func find(_ needle: String, in chars: [Character], from start: Int) -> Int? {
        let pattern = Array(needle)
        guard start >= 0, chars.count >= pattern.count else { return nil }
        var i = start
        while i + pattern.count <= chars.count {
            if Array(chars[i..<(i + pattern.count)]) == pattern { return i }
            i += 1
        }
        return nil
    }

    /// The `**` that closes bold: the last two stars of the first run of two or more (`***a***` is bold italic).
    private static func closing(_ chars: [Character], after start: Int) -> Int? {
        guard start < chars.count, !chars[start].isWhitespace else { return nil }
        var i = start
        while i < chars.count {
            guard chars[i] == "*" else {
                i += 1
                continue
            }
            let run = runLength(chars, at: i)
            if run >= 2, i > start, !chars[i - 1].isWhitespace { return i + run - 2 }
            i += run
        }
        return nil
    }

    /// The `*` that closes italic: a lone star after text, not before a space.
    private static func singleStar(_ chars: [Character], after start: Int) -> Int? {
        guard start < chars.count, !chars[start].isWhitespace, chars[start] != "*" else { return nil }
        var i = start
        while i < chars.count {
            if chars[i] == "*" {
                let run = runLength(chars, at: i)
                if run == 1, !chars[i - 1].isWhitespace { return i }
                i += run
            } else {
                i += 1
            }
        }
        return nil
    }

    private static func matchingBracket(_ chars: [Character], from start: Int) -> Int? {
        var depth = 0
        for i in start..<chars.count {
            if chars[i] == "[" { depth += 1 }
            if chars[i] == "]" {
                depth -= 1
                if depth == 0 { return i }
            }
        }
        return nil
    }
}

extension TaskLineMarkdown.Segment {
    fileprivate func hasSameStyle(as other: Self) -> Bool {
        bold == other.bold && italic == other.italic && code == other.code && strike == other.strike
    }
}

/// How an entry of the calendar or a card of a board looks (docs/09, docs/18): the colour tells the state, not the
/// text, which is always in the normal colour.
public enum TaskEntryAppearance: Sendable, Hashable {
    /// An open or in-progress task: the stripe on the left in the colour of the theme.
    case active
    /// A later occurrence of a recurring task: muted, dashed border, the repeat icon, cannot be dragged.
    case upcoming
    /// A done or cancelled task: struck through and muted.
    case finished

    public init(state: TaskState?, isPreview: Bool = false) {
        if isPreview {
            self = .upcoming
        } else if state == .done || state == .cancelled {
            self = .finished
        } else {
            self = .active
        }
    }

    public var isStruckThrough: Bool { self == .finished }
    public var isMuted: Bool { self != .active }
    public var showsStripe: Bool { self == .active }
    public var showsRepeatIcon: Bool { self == .upcoming }
    public var hasDashedBorder: Bool { self == .upcoming }
    public var isDraggable: Bool { self != .upcoming }
}

/// The width of the "No due date" column of the calendar: set by dragging its edge, kept between the limits.
public enum UndatedColumn {
    public static let minWidth: Double = 160
    public static let maxWidth: Double = 480
    public static let defaultWidth: Double = 220
    public static let widthKey = "calendarUndatedWidth"
    public static let collapsedKey = "calendarUndatedCollapsed"

    public static func clamped(_ width: Double) -> Double {
        guard width.isFinite else { return defaultWidth }
        return min(max(width, minWidth), maxWidth)
    }
}

import Foundation
import MarkdownKit
import Observation

/// A heading of the note for the outline.
public struct OutlineItem: Identifiable, Hashable, Sendable {
    /// The 0-based line of the heading.
    public let line: Int
    /// 1...6.
    public let level: Int
    public let title: String

    public var id: Int { line }
}

/// The outline of the open note (docs/09): its headings, and the section the caret, the scrolled editor or the preview is in
/// (whichever moved last).
@MainActor
@Observable
public final class OutlineModel {
    public private(set) var items: [OutlineItem] = []
    /// The line the caret (or the top of the editor or of the preview) is on; it decides the current section.
    public var currentLine = 0

    public init() {}

    /// Reads the headings of `text`.
    public func update(text: String) {
        let found = Self.items(in: text)
        if found != items { items = found }
    }

    /// The caret moved to the 0-based `line`: the section of the caret is current until the editor is scrolled.
    public func follow(caretLine line: Int) {
        currentLine = max(0, line)
    }

    /// The editor was scrolled by the user: the section of the first visible line (`topLine` is fractional, the
    /// part before the point is the line) is current until the caret moves.
    public func follow(topLine: Double) {
        guard topLine.isFinite else { return }
        currentLine = max(0, Int(topLine.rounded(.down)))
    }

    /// The preview was scrolled to the 0-based `line`.
    public func follow(previewLine line: Int) {
        currentLine = max(0, line)
    }

    /// The section `currentLine` is in: the last heading at or above it.
    public var current: OutlineItem? {
        items.last { $0.line <= currentLine }
    }

    /// The smallest level in the outline, so that a note that starts at `##` is not indented.
    public var baseLevel: Int { items.map(\.level).min() ?? 1 }

    /// Headings of `text` in the order of the note. Headings in code blocks, comments and the frontmatter are
    /// not headings for the parser, so they are not listed. Empty headings are left out.
    nonisolated public static func items(in text: String) -> [OutlineItem] {
        MarkdownDocument(text).headings.compactMap { heading in
            let title = clean(heading.text)
            return title.isEmpty ? nil : OutlineItem(line: heading.location.line, level: heading.level, title: title)
        }
    }

    /// The text of a heading without the markup the outline cannot show: `[[note|alias]]` becomes the alias,
    /// `[text](url)` the text, emphasis and code marks are dropped.
    nonisolated static func clean(_ text: String) -> String {
        var result = text
        let rules: [(String, String)] = [
            (#"\[\[([^\]|]*)\|([^\]]*)\]\]"#, "$2"),
            (#"\[\[([^\]]*)\]\]"#, "$1"),
            (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),
            (#"(\*\*|__|~~|==)"#, ""),
            (#"[`*]"#, ""),
        ]
        for (pattern, template) in rules {
            result = result.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return result.trimmingCharacters(in: .whitespaces)
    }
}

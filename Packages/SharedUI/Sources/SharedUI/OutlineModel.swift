import Foundation
import MarkdownKit
import Observation
import TasksKit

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
    /// The section the caret, the scrolled editor or the preview is in. It is stored (and so observed) only when
    /// the section changes, not on every line.
    public private(set) var current: OutlineItem?

    @ObservationIgnored private var line = 0
    /// How long the scroll that follows a jump (or a move of the caret the model has not read yet) is ignored.
    @ObservationIgnored static let scrollQuietPeriod: TimeInterval = 0.4
    @ObservationIgnored private var ignoreScrollUntil = Date.distantPast
    @ObservationIgnored private var caretLocation: Int?
    @ObservationIgnored private let now: () -> Date

    /// - Parameter now: the clock (a test sets its own).
    public init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    /// The line the caret (or the top of the editor or of the preview) is on; it decides the current section.
    public var currentLine: Int {
        get { line }
        set { move(to: newValue) }
    }

    /// Reads the headings of `text`.
    public func update(text: String) {
        let found = Self.items(in: text)
        if found != items {
            items = found
            move(to: line)
        }
    }

    private func move(to newLine: Int) {
        line = max(0, newLine)
        let section = items.last { $0.line <= line }
        if section != current { current = section }
    }

    /// The caret moved to the 0-based `line` (at the UTF-16 offset `location`): the section of the caret is current
    /// until the editor is scrolled.
    public func follow(caretLine line: Int, location: Int? = nil) {
        caretLocation = location
        move(to: line)
    }

    /// The editor was scrolled by the user: the section of the first visible line (`topLine` is fractional, the
    /// part before the point is the line) is current until the caret moves. Not while a jump is being shown, and
    /// not when the caret has moved since it was read (`caretLocation` is where it is now): typing at the bottom
    /// scrolls the editor, and that is the caret's doing.
    public func follow(topLine: Double, caretLocation actual: Int? = nil) {
        guard topLine.isFinite, now() >= ignoreScrollUntil else { return }
        if let actual, let known = caretLocation, actual != known { return }
        move(to: Int(topLine.rounded(.down)))
    }

    /// The preview was scrolled to the 0-based `line`.
    public func follow(previewLine line: Int) {
        move(to: line)
    }

    /// A click on a heading: it is current, and the scroll that shows it (it can leave it at the bottom edge) does
    /// not choose another one.
    public func jump(to line: Int) {
        ignoreScrollUntil = now().addingTimeInterval(Self.scrollQuietPeriod)
        move(to: line)
    }

    /// The smallest level in the outline, so that a note that starts at `##` is not indented.
    public var baseLevel: Int { items.map(\.level).min() ?? 1 }

    /// Headings of `text` in the order of the note. Headings in code blocks, comments and the frontmatter are
    /// not headings for the parser, so they are not listed. Empty headings are left out.
    nonisolated public static func items(in text: String) -> [OutlineItem] {
        // The heading of a habit record is shown as a word of the app (docs/07).
        let isHabit = HabitRecord.isHabit(note: text)
        return MarkdownDocument(text).headings.compactMap { heading in
            let word = heading.text.trimmingCharacters(in: .whitespaces).lowercased()
            let isRecord = isHabit && word == HabitRecord.heading
            let title = isRecord ? String(localized: "Log") : clean(heading.text)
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

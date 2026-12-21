import Foundation
import TasksKit

/// Where the date sheet of the iOS editor opens and how its value goes back into the text (docs/07, "Výběr data
/// a času v editoru"): the "Pick Date" suggestion after a typed `@`, or a tap on a date or a recurrence. The view
/// only presents the sheet; the rules are here, shared and tested on every platform.
public struct DateSheetRequest: Equatable, Sendable {
    /// What the sheet edits: the typed `@…`, an existing date or a recurrence.
    public let context: DatePickContext
    /// The caret (typed) or the tapped character the context was found at.
    public let index: Int
    /// The whole line (without its break) when the sheet opened; the value is written only into the same line.
    public let line: String

    /// Where dates can be picked at all: an editable Markdown text with no text being composed.
    public struct Editor: Sendable {
        public var isEditable: Bool
        public var isPlainText: Bool
        public var isComposing: Bool

        public init(isEditable: Bool, isPlainText: Bool, isComposing: Bool) {
            self.isEditable = isEditable
            self.isPlainText = isPlainText
            self.isComposing = isComposing
        }

        var allowsDates: Bool { isEditable && !isPlainText && !isComposing }
    }

    /// The `@` typed before the caret, for the "Pick Date" suggestion; nil with a selection, outside a plain line
    /// (`lineKind` at the caret: not in code, frontmatter or a table) or where dates cannot be picked.
    public static func typed(
        in text: NSString, selection: NSRange, editor: Editor, lineKind: LineKind
    ) -> DateSheetRequest? {
        guard selection.length == 0, editor.allowsDates, lineKind == .plain,
            let context = DatePicking.typingContext(in: text, caret: selection.location)
        else { return nil }
        return DateSheetRequest(context: context, index: selection.location, text: text)
    }

    /// The date or the recurrence under a tap at `index`; a typed `@` is not opened by a tap.
    public static func tapped(
        in text: NSString, at index: Int, editor: Editor, lineKind: LineKind
    ) -> DateSheetRequest? {
        guard editor.allowsDates, lineKind == .plain, let context = DatePicking.context(in: text, caret: index),
            context.origin != .typing
        else { return nil }
        return DateSheetRequest(context: context, index: index, text: text)
    }

    private init(context: DatePickContext, index: Int, text: NSString) {
        self.context = context
        self.index = index
        line = Self.line(in: text, at: context.range.location) ?? ""
    }

    /// The value the sheet starts with.
    public func startValue(today: TaskDate) -> DatePickerValue { DatePicking.startValue(for: context, today: today) }

    /// The one edit that writes `value` into `text` as it is now; nil when the line changed while the sheet was
    /// open (a sync may have put another date or recurrence there, which the values of the sheet must not
    /// overwrite) or when nothing would change.
    public func edit(applying value: DatePickerValue, in text: NSString, today: TaskDate) -> TextEdit? {
        let now =
            context.origin == .typing
            ? DatePicking.typingContext(in: text, caret: index) : DatePicking.context(in: text, caret: index)
        guard now == context, Self.line(in: text, at: context.range.location) == line else { return nil }
        return DatePicking.edit(applying: value, in: context, text: text, today: today)
    }

    private static func line(in text: NSString, at index: Int) -> String? {
        guard index <= text.length else { return nil }
        // The content without the line break: a line added below must not count as a change of this one.
        var start = 0
        var contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: index, length: 0))
        return text.substring(with: NSRange(location: start, length: contentsEnd - start))
    }
}

import Foundation
import MarkdownKit

/// An inline style that wraps the selection.
public enum InlineStyle: Sendable, Equatable {
    case bold
    case italic
    case strikethrough
    case highlight

    var marker: String {
        switch self {
        case .bold: "**"
        case .italic: "*"
        case .strikethrough: "~~"
        case .highlight: "=="
        }
    }
}

/// A key (or menu item) of the editor, independent of the platform. The behavior is in `EditorCommands`;
/// the table of keys is in `EditorKeyMap`.
public enum EditorCommand: Sendable, Equatable {
    /// Enter: continues a list or a task, ends a list on an empty item.
    case newline
    /// Tab: indents list items, moves to the next table cell.
    case indent
    /// ⇧Tab.
    case outdent
    /// ⌥↑.
    case moveUp
    /// ⌥↓.
    case moveDown
    /// ⌘Enter: open or in progress becomes done (and gets `done:`), done or cancelled becomes open.
    case toggleTask
    /// ⌘⇧. and ⌘⇧-: sets the state of a task; the same state again reopens it.
    case setTask(TaskMarkerState)
    /// ⌘B, ⌘I, ⌘⇧X, ⌘⇧H.
    case wrap(InlineStyle)
    /// ⇧⌘K (⌘K is the search of the app).
    case link
    /// ⌘1 to ⌘6; the same level again removes the heading.
    case heading(Int)
    /// ⌘/.
    case toggleComment
    /// A typed character (a pair is closed or completed).
    case typed(String)
    /// Backspace (an empty pair is removed together).
    case deleteBackward
    /// Inserts `#` (the start of a tag or a heading) at the selection.
    case insertTag
    /// Inserts `@` (the start of a date) at the selection.
    case insertDate
    /// Inserts `[[]]`, or wraps the selection in it.
    case insertWikiLink
    /// Inserts `![[]]`, or wraps the selection in it.
    case insertEmbed
    /// Turns the lines at the selection into open tasks (`- [ ] `).
    case insertTask
    /// Inserts a fenced code block, or fences the lines of the selection.
    case insertCodeBlock
    /// ⌘⌥Return, ⇧⌘⌥Return and ⌘⌥Backspace in a table: insert a row below or above, delete the row.
    case tableRow(TableRowAction)
    /// ⇧⌥⌘←/→, ⌃⌥⌘←/→ and ⌃⌥⌘⌫ in a table: insert a column left or right, move it, delete it.
    case tableColumn(TableColumnAction)
}

extension EditorCommand {
    fileprivate var isTableCommand: Bool {
        switch self {
        case .tableRow, .tableColumn: true
        default: false
        }
    }
}

/// The behavior of the keys from docs/03. Every function is pure: text, selection and context in, an edit or
/// `nil` (the platform does what it would do without the editor) out.
public enum EditorCommands {
    /// The keys of the table: rows and columns.
    private static func tableKey(
        _ command: EditorCommand, in text: NSString, selection: NSRange, context: EditorContext
    ) -> TextEdit? {
        switch command {
        case .tableRow(let action):
            TableRows.keyEdit(action, in: text, selection: selection, kind: context.lineKind)
        case .tableColumn(let action):
            TableColumns.keyEdit(action, in: text, selection: selection, kind: context.lineKind)
        default: nil
        }
    }

    /// The edit that `command` makes at `selection`, or `nil` when the key has no special meaning there.
    public static func edit(
        _ command: EditorCommand, in text: NSString, selection: NSRange, context: EditorContext = EditorContext()
    ) -> TextEdit? {
        if command.isTableCommand { return tableKey(command, in: text, selection: selection, context: context) }
        switch command {
        case .newline:
            return newline(in: text, selection: selection, context: context)
        case .indent:
            return indent(in: text, selection: selection, context: context, outdent: false)
        case .outdent:
            return indent(in: text, selection: selection, context: context, outdent: true)
        case .moveUp:
            return moveLines(in: text, selection: selection, down: false)
        case .moveDown:
            return moveLines(in: text, selection: selection, down: true)
        case .toggleTask:
            return toggleTask(in: text, selection: selection, context: context)
        case .setTask(let state):
            return setTask(state, in: text, selection: selection, context: context)
        case .wrap(let style):
            return wrap(style.marker, in: text, selection: selection)
        case .link:
            return link(in: text, selection: selection, context: context)
        case .heading(let level):
            return heading(level, in: text, selection: selection)
        case .toggleComment:
            return toggleComment(in: text, selection: selection)
        case .typed(let character):
            return typed(character, in: text, selection: selection, context: context)
        case .deleteBackward:
            return deleteBackward(in: text, selection: selection, context: context)
        case .insertTag, .insertDate, .insertWikiLink, .insertEmbed, .insertTask, .insertCodeBlock, .tableRow,
            .tableColumn:
            return insertion(command, in: text, selection: selection, context: context)
        }
    }
}

/// One replacement of a multi-line edit, in the coordinates of the old text.
struct Replacement {
    var range: NSRange
    var text: String
}

/// Where `position` is after the replacements (sorted, not overlapping).
func map(_ position: Int, through replacements: [Replacement]) -> Int {
    var delta = 0
    for replacement in replacements {
        let end = replacement.range.location + replacement.range.length
        let newLength = (replacement.text as NSString).length
        if position >= end {
            delta += newLength - replacement.range.length
        } else if position > replacement.range.location {
            return replacement.range.location + delta + min(position - replacement.range.location, newLength)
        } else {
            break
        }
    }
    return position + delta
}

/// One `TextEdit` for several replacements: replaces the span from the first to the last.
func combined(_ replacements: [Replacement], in text: NSString, selection: NSRange) -> TextEdit? {
    guard let first = replacements.first, let last = replacements.last else { return nil }
    let start = first.range.location
    let end = last.range.location + last.range.length
    var result = ""
    var position = start
    for replacement in replacements {
        result += text.substring(with: NSRange(location: position, length: replacement.range.location - position))
        result += replacement.text
        position = replacement.range.location + replacement.range.length
    }
    result += text.substring(with: NSRange(location: position, length: end - position))
    let newStart = map(selection.location, through: replacements)
    let newEnd = map(selection.location + selection.length, through: replacements)
    return TextEdit(
        range: NSRange(location: start, length: end - start), replacement: result,
        selection: NSRange(location: newStart, length: max(0, newEnd - newStart)))
}

extension EditorCommands {
    /// The lines touched by a selection: from the line of its start to the line of its end (a selection that
    /// ends at the start of a line does not include it).
    static func lineRanges(in text: NSString, selection: NSRange) -> [(full: NSRange, content: NSRange)] {
        var lines: [(full: NSRange, content: NSRange)] = []
        var current = text.lineParts(at: selection.location)
        lines.append(current)
        let end = selection.location + selection.length
        while current.full.location + current.full.length < end {
            let next = current.full.location + current.full.length
            guard next < text.length else { break }
            current = text.lineParts(at: next)
            lines.append(current)
        }
        return lines
    }
}

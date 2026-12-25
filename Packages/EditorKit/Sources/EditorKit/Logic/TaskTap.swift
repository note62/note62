import Foundation
import MarkdownKit

/// The tap on the checkbox of a task in the editor on iOS (docs/03, "Klepnutí na iOS"): what is under the finger
/// and what the tap changes. Free of UIKit; the controller only knows where the glyphs are.
enum TaskTap {
    /// The width of a finger target.
    static let minimumWidth: CGFloat = 44

    /// The `[` of the checkbox of the task on the line at `location` when a tap may toggle it: the note can be
    /// edited and is Markdown, and the tokenizer reads the marker as a task (not in code, a comment or the
    /// frontmatter).
    static func checkbox(
        in text: NSString, at location: Int, isEditable: Bool, isPlainText: Bool, tokens: (Range<Int>) -> [Token]
    ) -> Int? {
        guard isEditable, !isPlainText, location <= text.length,
            let box = EditorCommands.checkboxStart(in: text, at: location),
            tokens(box..<(box + 1)).contains(where: { token in
                if case .taskCheckbox = token.kind { return true }
                return false
            })
        else { return nil }
        return box
    }

    /// Where the text of the task with the checkbox at `box` starts (after `]` and its spaces).
    static func textStart(in text: NSString, box: Int) -> Int {
        let content = text.lineParts(at: box).content
        let item = ListLine.parse(text.substring(with: content))
        return content.location + (item?.contentStart ?? 0)
    }

    /// The area that takes the tap, on the line of the task: it ends where the text starts, so no letter of the
    /// text is covered, and reaches back over the checkbox and the marker to at least `minimumWidth`.
    /// `textStartX` left of the checkbox means a right-to-left line, where the area is mirrored.
    static func target(checkbox: CGRect, textStartX: CGFloat) -> CGRect {
        let isRightToLeft = textStartX < checkbox.midX
        let start =
            isRightToLeft
            ? max(checkbox.maxX, textStartX + minimumWidth) : min(checkbox.minX, textStartX - minimumWidth)
        return CGRect(
            x: min(start, textStartX), y: checkbox.minY, width: abs(start - textStartX), height: checkbox.height)
    }

    /// The edit of a tap on the checkbox at `box`: what the command does on that task, with the user's selection
    /// carried over to the same text (the command's own selection drops a range on a recurring task and is made
    /// for the caret on the task).
    static func edit(box: Int, in text: NSString, selection: NSRange, toggle: (NSRange) -> TextEdit?) -> TextEdit? {
        guard var edit = toggle(NSRange(location: box, length: 0)) else { return nil }
        let new = edit.applying(to: text as String) as NSString
        let old = text.lineParts(at: box).content
        // A recurring task gains or loses a line above itself; the task moves by that many lines.
        let oldStarts = lineStarts(of: text)
        let newStarts = lineStarts(of: new)
        let line = oldStarts.lastIndex { $0 <= box } ?? 0
        let moved = max(0, min(newStarts.count - 1, line + newStarts.count - oldStarts.count))
        let task = new.lineParts(at: newStarts[moved]).content
        // What the command changed inside the line: the marker, `done:` put in or taken out (before a block ID).
        let changes = Array(new.substring(with: task).utf16).difference(from: Array(text.substring(with: old).utf16))
        func map(_ position: Int, startsRange: Bool) -> Int {
            if position > NSMaxRange(old) { return position + new.length - text.length }
            guard position >= old.location else { return min(position, task.location) }
            let column = position - old.location
            var moved = column
            for case .remove(let offset, _, _) in changes.removals where offset < column { moved -= 1 }
            // Text put in at the position goes before the start of a selection and after a caret or an end.
            for case .insert(let offset, _, _) in changes.insertions
            where offset < moved || (startsRange && offset == moved) {
                moved += 1
            }
            return task.location + min(moved, task.length)
        }
        let start = map(selection.location, startsRange: selection.length > 0)
        let end = selection.length > 0 ? map(NSMaxRange(selection), startsRange: false) : start
        edit.selection = NSRange(location: start, length: max(0, end - start))
        return edit
    }

    private static func lineStarts(of text: NSString) -> [Int] {
        var starts = [0]
        var location = 0
        while location < text.length {
            var end = 0
            var contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            if end > contentsEnd { starts.append(end) }
            location = end
        }
        return starts
    }
}

import CoreGraphics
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

    /// The edit of a tap on the checkbox at `box`. The user's selection stays: on the line of the task the command
    /// runs with it (exactly as ⌘Enter), elsewhere it runs on the task and `keeping` is the selection to carry over.
    static func edit(
        box: Int, in text: NSString, selection: NSRange, toggle: (NSRange) -> TextEdit?
    ) -> (edit: TextEdit, keeping: NSRange?)? {
        let isOnLine = text.lineParts(at: selection.location).content == text.lineParts(at: box).content
        guard let edit = toggle(isOnLine ? selection : NSRange(location: box, length: 0)) else { return nil }
        return (edit, isOnLine ? nil : selection)
    }
}

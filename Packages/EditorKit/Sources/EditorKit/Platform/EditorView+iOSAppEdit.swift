#if canImport(UIKit) && !canImport(AppKit)
import UIKit

extension UITextView {
    /// Puts `replacement` in place of `range`, character for character, as an edit of the app (#1378).
    ///
    /// It is typed over the selection (`insertText`, `deleteBackward`), so UIKit keeps the undo history. Not with
    /// `replace(_:withText:)`: for a view that is not first responder (covered by the drawing screen or the scanner,
    /// another field focused) that one ignores `smartDashesType` and turns lines of `---` into em dashes, also ones
    /// that were in the note before. The text input still has the text in its hands, so the whole text is compared
    /// afterwards; a difference is corrected in the storage, and the undo history, which no longer fits the text, is
    /// dropped. Whether it was corrected: the delegate has not heard about that text.
    @discardableResult func writeExactly(_ replacement: String, in range: NSRange) -> Bool {
        let expected = (text as NSString).replacingCharacters(in: range, with: replacement)
        selectedRange = range
        if !replacement.isEmpty {
            insertText(replacement)
        } else if range.length > 0 {
            deleteBackward()
        }
        // By code units (`==` of strings takes differently composed letters for the same), and without copying the
        // text when nothing differs, which is the case after every edit that went well.
        guard !(textStorage.string as NSString).isEqual(to: expected),
            let difference = TextDiff.between(text, expected)
        else { return false }
        textStorage.replaceCharacters(in: difference.range, with: difference.replacement)
        selectedRange = NSRange(location: range.location + (replacement as NSString).length, length: 0)
        undoManager?.removeAllActions()
        return true
    }
}
#endif

#if canImport(AppKit) || canImport(UIKit)
import Foundation

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Leaves the hidden lines of a note (``HiddenNoteID``) out of the layout: the content storage does not hand their
/// paragraphs to the layout manager. Shared by `NSTextView` and `UITextView`.
final class HiddenLines: NSObject, NSTextContentStorageDelegate {
    /// The hidden UTF-16 range of the text; read by the content storage while it lays out, on the main thread.
    nonisolated(unsafe) private(set) var range: NSRange?
    /// Off for plain text (a diagram source, a data file): nothing is hidden there.
    nonisolated(unsafe) var isEnabled = true

    /// Reads the hidden range of `text` again. Returns the part of the text whose layout has to be made again (the
    /// old and the new range together) when the range changed, nil when it did not.
    @MainActor
    func update(_ text: NSString) -> NSRange? {
        let new = isEnabled ? HiddenNoteID.range(in: text) : nil
        guard new != range else { return nil }
        let old = range
        range = new
        switch (old, new) {
        case (let old?, let new?): return NSUnionRange(old, new)
        case (let old?, nil): return old
        case (nil, let new?): return new
        case (nil, nil): return nil
        }
    }

    func textContentManager(
        _ textContentManager: NSTextContentManager, shouldEnumerate textElement: NSTextElement,
        options: NSTextContentManager.EnumerationOptions = []
    ) -> Bool {
        guard let range, let elementRange = textElement.elementRange else { return true }
        let origin = textContentManager.documentRange.location
        let start = textContentManager.offset(from: origin, to: elementRange.location)
        let end = textContentManager.offset(from: origin, to: elementRange.endLocation)
        return !(start >= range.location && end <= NSMaxRange(range) && end > start)
    }

    /// Invalidates the layout after the hidden lines changed: they are in the frontmatter at the start, so from there
    /// through the end of `stale` (the old and the new range; the old one may have moved with the edit) in a text
    /// `length` long. False when the range is not in the text.
    @discardableResult
    static func invalidate(_ stale: NSRange, length: Int, in manager: NSTextLayoutManager) -> Bool {
        guard let content = manager.textContentManager,
            let end = content.location(content.documentRange.location, offsetBy: min(length, NSMaxRange(stale))),
            let range = NSTextRange(location: content.documentRange.location, end: end)
        else { return false }
        manager.invalidateLayout(for: range)
        return true
    }
}

#if canImport(AppKit)
extension EditorController {
    /// Lays out `stale` again and takes the caret out of the hidden lines.
    func hiddenLinesChanged(_ stale: NSRange) {
        let length = (textView.string as NSString).length
        if let manager = textView.textLayoutManager, HiddenLines.invalidate(stale, length: length, in: manager) {
            manager.textViewportLayoutController.layoutViewport()
        }
        let selection = textView.selectedRange()
        let allowed = core.allowedSelection(selection, from: selection)
        if allowed != selection { textView.setSelectedRange(allowed) }
    }

    func textView(
        _ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange,
        toCharacterRange new: NSRange
    ) -> NSRange {
        core.allowedSelection(new, from: old)
    }
}
#endif
#endif

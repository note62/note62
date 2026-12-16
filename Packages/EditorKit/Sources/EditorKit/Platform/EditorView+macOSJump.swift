#if canImport(AppKit)
import AppKit

extension EditorController {
    /// The line of the cursor changed (its marks are shown or hidden), so its layout is made again. Not while a click
    /// is tracked: a line that has no layout under the pointer makes TextKit 2 answer a point there with the end of
    /// the document, and a double click then selects from the click to the end of the text. The line is laid out
    /// again at once, so that the next click of a double click finds it.
    func invalidateLine(_ line: NSRange) {
        guard !textView.isTrackingMouse else {
            invalidatedLines.append(line)
            return
        }
        relayout(line)
    }

    func flushInvalidatedLines() {
        let lines = invalidatedLines
        invalidatedLines = []
        for line in lines { relayout(line) }
    }

    private func relayout(_ line: NSRange) {
        guard let manager = textView.textLayoutManager, let content = manager.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: line.location),
            let end = content.location(start, offsetBy: line.length),
            let range = NSTextRange(location: start, end: end)
        else { return }
        manager.invalidateLayout(for: range)
        manager.ensureLayout(for: range)
    }
    func placeCaret(at location: Int) {
        let range = NSRange(location: min(max(location, 0), (textView.string as NSString).length), length: 0)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        textView.window?.makeFirstResponder(textView)
    }
}
#endif

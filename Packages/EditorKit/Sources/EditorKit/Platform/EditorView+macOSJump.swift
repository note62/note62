#if canImport(AppKit)
import AppKit

extension EditorController {
    /// The line of the cursor changed (its marks are shown or hidden), so its layout is made again. While a click is
    /// tracked the line is only noted: a line that has no layout under the pointer makes TextKit 2 answer a point
    /// there with the end of the document, and a double click then selects from the click to the end of the text.
    /// ``flushInvalidatedLines()`` lays the lines out when the click ends, in time for the next click of a double
    /// click. Otherwise (typing, arrow keys) the layout is only invalidated and made lazily.
    func invalidateLine(_ line: NSRange) {
        if textView.isTrackingMouse {
            invalidatedLines.insert(line)
        } else {
            invalidate(line, layingOut: false)
        }
    }

    /// The click that was tracked ended: the lines noted meanwhile are invalidated and laid out at once.
    func flushInvalidatedLines() {
        let lines = invalidatedLines
        invalidatedLines = []
        for line in lines { invalidate(line, layingOut: true) }
    }

    private func invalidate(_ line: NSRange, layingOut: Bool) {
        guard let manager = textView.textLayoutManager, let content = manager.textContentManager,
            let start = content.location(content.documentRange.location, offsetBy: line.location),
            let end = content.location(start, offsetBy: line.length),
            let range = NSTextRange(location: start, end: end)
        else { return }
        manager.invalidateLayout(for: range)
        if layingOut { manager.ensureLayout(for: range) }
    }

    func placeCaret(at location: Int) {
        let range = NSRange(location: min(max(location, 0), (textView.string as NSString).length), length: 0)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        giveKeyboard(attempts: 10)
    }

    /// The view may not be in a window yet when the caret is asked for as the note appears (the mode just changed):
    /// it asks again a moment later, a few times.
    private func giveKeyboard(attempts: Int) {
        if let window = textView.window {
            window.makeFirstResponder(textView)
            return
        }
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(30)) { [weak self] in
            self?.giveKeyboard(attempts: attempts - 1)
        }
    }
}
#endif

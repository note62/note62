#if canImport(AppKit)
import AppKit

extension EditorController {
    /// The most matches that are drawn: a search for one letter in a long note would otherwise mark every one.
    static let markedMatchLimit = 2000

    /// Draws the matches of the search as a background of the text (rendering attributes of the layout: the text
    /// storage, the highlighting and the undo history are not touched). `current` gets a stronger one.
    func showSearchMatches(_ ranges: [NSRange], current: NSRange?) {
        guard let manager = textView.textLayoutManager, let content = manager.textContentManager else { return }
        manager.removeRenderingAttribute(.backgroundColor, for: manager.documentRange)
        let length = textView.textStorage?.length ?? 0
        func textRange(_ range: NSRange) -> NSTextRange? {
            guard NSMaxRange(range) <= length,
                let start = content.location(content.documentRange.location, offsetBy: range.location),
                let end = content.location(start, offsetBy: range.length)
            else { return nil }
            return NSTextRange(location: start, end: end)
        }
        let others = NSColor.findHighlightColor.withAlphaComponent(0.4)
        for range in ranges.prefix(Self.markedMatchLimit) where range != current {
            if let found = textRange(range) {
                manager.addRenderingAttribute(.backgroundColor, value: others, for: found)
            }
        }
        if let current, let found = textRange(current) {
            manager.addRenderingAttribute(.backgroundColor, value: NSColor.findHighlightColor, for: found)
        }
    }

    func focusEditor() {
        textView.window?.makeFirstResponder(textView)
    }
}
#endif

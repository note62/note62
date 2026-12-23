#if canImport(UIKit) && !canImport(AppKit)
import UIKit

/// The place in the note that another size of the text must not lose.
extension EditorController {
    /// The place in the note: the caret while it is on screen, otherwise the first character shown, and how far
    /// below the top of the view it is. `nil` at the very top, which stays the top by itself.
    func currentPlace() -> (index: Int, distance: CGFloat)? {
        let top = textView.contentOffset.y + textView.adjustedContentInset.top
        guard top > 0, textView.bounds.height > 0 else { return nil }
        let bottom = textView.contentOffset.y + textView.bounds.height - textView.adjustedContentInset.bottom
        var index = textView.selectedRange.location
        var rect = caretRect(at: index)
        if rect.map({ $0.minY < textView.contentOffset.y || $0.minY >= bottom }) ?? true {
            let y = top + 1 - textView.textContainerInset.top
            guard let first = textView.textLayoutManager?.firstIndex(atHeight: y) else { return nil }
            index = first
            rect = caretRect(at: first)
        }
        return rect.map { (index, $0.minY - textView.contentOffset.y) }
    }

    func restore(_ place: (index: Int, distance: CGFloat)) {
        core.highlight.style(through: place.index)
        textView.layoutIfNeeded()
        // The layout is lazy: bringing the place into view lays out the lines around it before it is measured.
        textView.scrollRangeToVisible(NSRange(location: place.index, length: 0))
        textView.layoutIfNeeded()
        guard let rect = caretRect(at: place.index) else { return }
        let top = -textView.adjustedContentInset.top
        let end = textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom
        let y = min(max(rect.minY - place.distance, top), max(top, end))
        textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: y), animated: false)
    }

    private func caretRect(at index: Int) -> CGRect? {
        textView.position(from: textView.beginningOfDocument, offset: index).map { textView.caretRect(for: $0) }
    }
}
#endif

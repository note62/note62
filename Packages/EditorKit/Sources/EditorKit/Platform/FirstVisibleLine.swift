#if canImport(AppKit) || canImport(UIKit)
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

extension NSTextLayoutManager {
    /// The first character of the line at the height `y` (in the coordinates of the text container), or of the first
    /// line below it. Only the height counts, unlike a hit test: a line that is indented or written right to left
    /// does not reach the margin. `nil` below the last line.
    func firstIndex(atHeight y: CGFloat) -> Int? {
        // Close to what is shown, so that the whole note above it is not walked.
        let viewport = textViewportLayoutController.viewportRange?.location
        let top = viewport.flatMap { textLayoutFragment(for: $0)?.layoutFragmentFrame.minY }
        let from = (top ?? .infinity) <= y ? viewport : documentRange.location
        var result: Int?
        enumerateTextLayoutFragments(from: from, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            guard frame.maxY > y, let start = fragment.textElement?.elementRange?.location else { return true }
            let line = fragment.textLineFragments.first { frame.minY + $0.typographicBounds.maxY > y }
            guard let line else { return true }
            result = self.offset(from: self.documentRange.location, to: start) + line.characterRange.location
            return false
        }
        return result
    }
}
#endif

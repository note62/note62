#if canImport(AppKit)
import AppKit

/// Keeps the column of the arrows up and down over shorter visual lines. On TextKit 2 the first vertical step comes
/// with a selection that carries no column (`anchorPositionOffset`) and TextKit puts none into its answer, so every
/// step starts from where the last one ended and a short line (or the short rest of a wrapped one) moves the column
/// for good. The column is given to the first step here; TextKit carries it on, `NSTextView` drops it when the
/// caret moves another way, and where the caret goes is still decided by TextKit.
final class ColumnKeepingNavigation: NSTextSelectionNavigation {
    override func destinationSelection(
        for textSelection: NSTextSelection, direction: NSTextSelectionNavigation.Direction,
        destination: NSTextSelectionNavigation.Destination, extending: Bool, confined: Bool
    ) -> NSTextSelection? {
        func step() -> NSTextSelection? {
            super.destinationSelection(
                for: textSelection, direction: direction, destination: destination, extending: extending,
                confined: confined)
        }
        let next = step()
        guard direction == .up || direction == .down, textSelection.anchorPositionOffset < 0,
            let manager = textSelectionDataSource as? NSTextLayoutManager,
            let from = textSelection.textRanges.first, let to = next?.textRanges.first
        else { return next }
        // The end of the selection that the step moves: when it extends, the one it did not keep.
        let movesEnd = extending ? from.location.compare(to.location) == .orderedSame : direction == .down
        let origin = movesEnd ? from.endLocation : from.location
        guard let column = horizontalOffset(of: origin, affinity: textSelection.affinity, in: manager) else {
            return next
        }
        textSelection.anchorPositionOffset = column
        return step()
    }

    /// Where the caret at `location` is, from the left of the text container.
    private func horizontalOffset(
        of location: NSTextLocation, affinity: NSTextSelection.Affinity, in manager: NSTextLayoutManager
    ) -> CGFloat? {
        let range = NSTextRange(location: location)
        manager.ensureLayout(for: range)
        var found: CGFloat?
        manager.enumerateTextSegments(
            in: range, type: .standard, options: affinity == .upstream ? .upstreamAffinity : []
        ) { _, frame, _, _ in
            found = frame.minX
            return false
        }
        return found
    }
}

extension EditorTextView {
    /// The parts of the TextKit 2 layout the editor replaces: its fragments and the column of the arrows.
    func setUpLayout(delegate: any NSTextLayoutManagerDelegate) {
        guard let manager = textLayoutManager else { return }
        manager.delegate = delegate
        manager.textSelectionNavigation = ColumnKeepingNavigation(dataSource: manager)
    }
}
#endif

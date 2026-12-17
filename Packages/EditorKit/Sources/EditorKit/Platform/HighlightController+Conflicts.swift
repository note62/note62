#if canImport(AppKit) || canImport(UIKit)
import Foundation
import MarkdownKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// The conflict markers Git left in a note (docs/03): the marker lines and the two sides are drawn on top of the
/// styles of the tokens.
extension HighlightController {
    /// The four markers; an edit that touches none of them cannot start, end or change a conflict.
    private static let markerStarts = ["<<<<<<<", "|||||||", "=======", ">>>>>>>"]

    /// Finds the conflicts of the whole text (the note was loaded).
    func loadConflicts() {
        conflicts = isPlainText ? [] : ConflictMarkers.scan(storage.string)
    }

    /// Paints the markers and the sides of the conflicts that lie in `range`, after the tokens were painted.
    func paintConflicts(in range: Range<Int>) {
        guard !conflicts.isEmpty else { return }
        for run in ConflictStylePlanner.runs(for: conflicts, in: range) {
            let range = NSRange(location: run.range.lowerBound, length: run.range.count)
            storage.addAttributes(style.attributes(for: run.style), range: range)
        }
    }

    /// Finds the conflicts again after an edit, when it can matter: a note that has some, or an edit that touches
    /// a line with a marker. Returns the range (in the text after the edit) whose conflict styling changed, so that
    /// it is painted again; `nil` when nothing changed but the positions.
    func refreshConflicts(afterEdit edited: NSRange, oldLength: Int) -> Range<Int>? {
        guard !isPlainText else { return nil }
        let string = storage.string as NSString
        if conflicts.isEmpty {
            let lines = string.lineRange(for: edited)
            let touched = string.substring(with: lines)
            guard Self.markerStarts.contains(where: { touched.contains($0) }) else { return nil }
        }
        let old = conflicts
        let new = ConflictMarkers.scan(storage.string)
        conflicts = new
        let delta = edited.length - oldLength
        // Where a position of the text before the edit is after it.
        func moved(_ offset: Int) -> Int {
            let end = edited.location + oldLength
            let result = offset < edited.location ? offset : (offset >= end ? offset + delta : edited.location)
            return min(max(result, 0), string.length)
        }
        var first = 0
        while first < old.count, first < new.count, old[first].shape == new[first].shape { first += 1 }
        var suffix = 0
        while suffix < min(old.count, new.count) - first {
            guard old[old.count - 1 - suffix].shape == new[new.count - 1 - suffix].shape else { break }
            suffix += 1
        }
        let oldChanged = old[first..<(old.count - suffix)]
        let newChanged = new[first..<(new.count - suffix)]
        guard !oldChanged.isEmpty || !newChanged.isEmpty else { return nil }
        var lower = Int.max
        var upper = 0
        for conflict in oldChanged {
            lower = min(lower, moved(conflict.range.lowerBound))
            upper = max(upper, moved(conflict.range.upperBound))
        }
        for conflict in newChanged {
            lower = min(lower, conflict.range.lowerBound)
            upper = max(upper, conflict.range.upperBound)
        }
        let aligned = string.lineRange(for: NSRange(location: lower, length: max(0, upper - lower)))
        return aligned.location..<NSMaxRange(aligned)
    }

    /// Paints `region` again, as far as the note is styled.
    func repaintConflicts(in region: Range<Int>) {
        if syntax.needsRecompute {
            styledEnd = min(styledEnd, region.lowerBound)
            return
        }
        let upper = min(region.upperBound, styledEnd)
        if region.lowerBound < upper { paint(region.lowerBound..<upper) }
        // What lies beyond the styled part is painted by the slices with the new conflicts.
    }
}
#endif

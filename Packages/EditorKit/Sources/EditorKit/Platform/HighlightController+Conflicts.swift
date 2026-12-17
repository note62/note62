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
    /// The four markers; an edit that touches none of them cannot start, end or change a conflict by itself.
    private static let markerStarts = ["<<<<<<<", "|||||||", "=======", ">>>>>>>"]

    /// Finds the conflicts of the whole text (the note was loaded).
    func loadConflicts() {
        guard !isPlainText else {
            hasMarkerLines = false
            setConflicts([])
            return
        }
        let found = scanConflicts()
        hasMarkerLines = found.hasMarkerLines
        setConflicts(found.conflicts)
    }

    /// Scans the text with the tokens the editor has: only the lines that look like a marker are looked up.
    private func scanConflicts() -> ConflictMarkers.Scan {
        ConflictMarkers.analyze(storage.string) { offset in
            syntax.tokens(in: offset..<(offset + 1)).contains { ConflictMarkers.excludesMarkers($0.kind) }
        }
    }

    /// The scan an edit had to put off, now that the tokens are complete.
    func runPendingConflictScan() {
        guard conflictScanPending, !syntax.needsRecompute else { return }
        if let region = refreshConflicts(afterEdit: NSRange(location: 0, length: 0), oldLength: 0, force: true) {
            repaintConflicts(in: region)
        }
    }

    /// Keeps the conflicts and tells the session when what the strip shows (how many, on which lines) changed.
    private func setConflicts(_ new: [MergeConflict]) {
        let changed = conflicts.map(\.line) != new.map(\.line)
        conflicts = new
        if changed { onConflictsChange?(new) }
    }

    /// Paints the markers and the sides of the conflicts that lie in `range`, after the tokens were painted.
    func paintConflicts(in range: Range<Int>) {
        guard !conflicts.isEmpty else { return }
        for run in ConflictStylePlanner.runs(for: conflicts, in: range) {
            let range = NSRange(location: run.range.lowerBound, length: run.range.count)
            storage.addAttributes(style.attributes(for: run.style), range: range)
        }
    }

    /// Finds the conflicts again after an edit, when it can matter: the note has some, has a line that looks like a
    /// marker (an edit of a fence or of `$$` can bring it out of a code block or into one), or the edit touches a
    /// line with a marker. Returns the range (in the text after the edit) whose conflict styling changed, so that it
    /// is painted again; `nil` when nothing changed but the positions.
    func refreshConflicts(afterEdit edited: NSRange, oldLength: Int, force: Bool = false) -> Range<Int>? {
        guard !isPlainText else { return nil }
        let string = storage.string as NSString
        if conflicts.isEmpty, !hasMarkerLines, !force {
            let touched = string.substring(with: string.lineRange(for: edited))
            guard Self.markerStarts.contains(where: { touched.contains($0) }) else { return nil }
        }
        // The block structure is not settled yet: the slices finish it and the scan follows (`isFullyStyled`).
        guard !syntax.needsRecompute else {
            conflictScanPending = true
            return nil
        }
        conflictScanPending = false
        let old = conflicts
        let found = scanConflicts()
        hasMarkerLines = found.hasMarkerLines
        let new = found.conflicts
        setConflicts(new)
        let delta = edited.length - oldLength
        // Where a position of the text before the edit is after it.
        func moved(_ offset: Int) -> Int {
            let end = edited.location + oldLength
            let result = offset < edited.location ? offset : (offset >= end ? offset + delta : edited.location)
            return min(max(result, 0), string.length)
        }
        // The same conflict: the same parts, in the place the edit moved it to. Equal shapes alone would match
        // a conflict that is gone with another that looks like it.
        func same(_ before: MergeConflict, _ after: MergeConflict) -> Bool {
            before.shape == after.shape && moved(before.range.lowerBound) == after.range.lowerBound
                && moved(before.range.upperBound) == after.range.upperBound
        }
        var first = 0
        while first < old.count, first < new.count, same(old[first], new[first]) { first += 1 }
        var suffix = 0
        while suffix < min(old.count, new.count) - first {
            guard same(old[old.count - 1 - suffix], new[new.count - 1 - suffix]) else { break }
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

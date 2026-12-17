import Foundation

/// Where the other side of the note lands when the mode changes (docs/04, "Výběr a vstup do editace"): ⌘E off the
/// preview takes the editor to what was selected, or to the line at the top of the preview; ⌘E back scrolls the
/// preview to the cursor of the editor. A pure function of what both sides show, so that it is tested without a window.
enum ViewTransition {
    enum Landing: Equatable {
        /// Nothing moves (side by side the two scroll together already).
        case none
        /// The editor selects the source of these lines (0-based, inclusive).
        case selectLines(ClosedRange<Int>)
        /// The editor puts its cursor at the line that is at the top of the preview, and shows it at its own top.
        case topOfPreview
        /// The preview scrolls to this source line.
        case scrollPreview(toLine: Double)
    }

    /// How many lines above the cursor the preview starts, so that the cursor is not at its very top edge.
    static let previewContext = 3

    static func landing(
        from old: ViewMode, to new: ViewMode, previewSelection: ClosedRange<Int>?, caretLine: Int
    ) -> Landing {
        switch (old, new) {
        case (.preview, .editor), (.split, .editor):
            if let previewSelection { return .selectLines(previewSelection) }
            // side by side the editor is scrolled together with the preview already
            return old == .preview ? .topOfPreview : .none
        case (.editor, .preview):
            return .scrollPreview(toLine: Double(max(0, caretLine - previewContext)))
        default:
            return .none
        }
    }
}

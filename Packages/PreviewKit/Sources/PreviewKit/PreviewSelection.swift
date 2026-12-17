import Foundation

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// What the reader selected in the preview, in terms of the source (docs/04, "Výběr a vstup do editace").
public enum PreviewSelection {
    /// The source lines `lines` (0-based, inclusive) of `text`, joined by a line feed; lines beyond the end of the
    /// text are left out. This is what "Copy as Markdown" puts on the pasteboard: the source of the blocks the
    /// selection touches, not only of the characters it covers (a rendered selection has no exact source).
    public static func markdown(of lines: ClosedRange<Int>, in text: String) -> String {
        let all = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.lowerBound < all.count else { return "" }
        let last = min(lines.upperBound, all.count - 1)
        return all[lines.lowerBound...last].joined(separator: "\n")
    }
}

extension PreviewController {
    /// The source lines (0-based, inclusive) the reader has selected in the page, or nil. A selection measured in an
    /// older text is not given: the page reports it again after every render.
    public var selectedLines: ClosedRange<Int>? {
        guard let report = reportedSelection, isCurrent(report.stamp) else { return nil }
        return report.lines
    }

    /// The Markdown of the selection of the page (see ``PreviewSelection/markdown(of:in:)``), nil without a selection.
    public func selectionMarkdown() -> String? {
        guard let lines = selectedLines, let text = lastText else { return nil }
        let markdown = PreviewSelection.markdown(of: lines, in: text)
        return markdown.isEmpty ? nil : markdown
    }

    /// "Copy as Markdown": puts the source of the selection on the pasteboard. Returns false when nothing is
    /// selected in the page.
    @discardableResult
    public func copySelectionAsMarkdown() -> Bool {
        guard let markdown = selectionMarkdown() else { return false }
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = markdown
        #endif
        return true
    }
}

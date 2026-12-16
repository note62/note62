#if canImport(AppKit)
import AppKit

extension EditorTextView {
    /// A double click selects the word and a triple click the paragraph, like in every text field. AppKit does it
    /// itself; when it left nothing selected, the selection is made here.
    func selectClickedWordIfNeeded(_ event: NSEvent, at index: Int) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard event.clickCount >= 2, flags.isDisjoint(with: [.command, .shift, .option, .control]),
            selectedRange().length == 0, let range = clickSelection(clickCount: event.clickCount, at: index)
        else { return }
        setSelectedRange(range)
    }

    /// What the click number `clickCount` selects at the insertion point `index`: the word (2) or the paragraph (3 and
    /// more), `nil` for a single click or when there is nothing to select there (an empty line).
    func clickSelection(clickCount: Int, at index: Int) -> NSRange? {
        guard clickCount >= 2 else { return nil }
        let granularity: NSSelectionGranularity = clickCount == 2 ? .selectByWord : .selectByParagraph
        let range = selectionRange(forProposedRange: NSRange(location: index, length: 0), granularity: granularity)
        return range.length > 0 ? range : nil
    }
}

extension EditorController {
    func placeCaret(at location: Int) {
        let range = NSRange(location: min(max(location, 0), (textView.string as NSString).length), length: 0)
        textView.setSelectedRange(range)
        textView.scrollRangeToVisible(range)
        textView.window?.makeFirstResponder(textView)
    }
}
#endif

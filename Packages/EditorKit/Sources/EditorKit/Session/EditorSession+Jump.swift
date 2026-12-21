import Foundation

extension EditorSession {
    /// Selects the source of the lines `lines` (0-based, inclusive), scrolls to it and gives the keyboard to the editor
    /// (the selection of the preview, ⌘E). Before a text view is attached the request waits for it.
    public func reveal(lines: ClosedRange<EditorLine>) {
        let lines = lines.lowerBound.value...lines.upperBound.value
        jump { buffer in
            buffer.reveal(SourceJump.range(ofLines: lines, in: buffer.text as NSString))
            buffer.focusEditor()
        }
    }

    /// Puts the cursor where the preview was clicked (⌥-click): on the 0-based `line`, in the `occurrence`-th whole
    /// word `word` of it, `offset` characters into the word; without a word, at the start of the line. The editor gets
    /// the keyboard. With `source` (the 0-based line and the column in it, as the parser of the preview knows them)
    /// the cursor goes straight there; the word is the way only where the page has no position or the note has no
    /// such place any more.
    public func place(
        line: EditorLine, word: String?, occurrence: Int = 0, offset: Int = 0,
        source: (line: EditorLine, column: Int)? = nil
    ) {
        jump { buffer in
            let text = buffer.text as NSString
            if let source, let at = SourceJump.offset(line: source.line.value, column: source.column, in: text) {
                buffer.placeCaret(at: at)
                return
            }
            let at = SourceJump.caret(line: line.value, word: word, occurrence: occurrence, offset: offset, in: text)
            buffer.placeCaret(at: at)
        }
    }

    /// Puts the cursor at the start of the line at the top of the preview and shows that (fractional) line at the top
    /// of the editor (⌘E off the preview without a selection).
    public func place(atTopLine line: Double) {
        guard line.isFinite, line >= 0 else { return }
        jump { buffer in
            buffer.placeCaret(at: SourceJump.lineStart(Int(line), in: buffer.text as NSString))
            buffer.scroll(toTopLine: line)
        }
    }

    /// The 0-based line the cursor (the start of the selection) is on.
    public var caretLine: EditorLine {
        EditorLine(SourceJump.line(at: selection.location, in: text as NSString))
    }

    /// Runs a jump on the text view, or when one is attached.
    private func jump(_ action: @escaping @MainActor (any EditorBuffer) -> Void) {
        guard let buffer else {
            pendingJump = action
            return
        }
        action(buffer)
    }
}

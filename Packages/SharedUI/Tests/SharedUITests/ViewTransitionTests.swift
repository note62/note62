import Testing

@testable import SharedUI

@Suite struct ViewTransitionTests {
    @Test func theEditorLandsOnTheSelectionOfThePreview() {
        #expect(
            ViewTransition.landing(from: .preview, to: .editor, previewSelection: 4...9, caretLine: 0)
                == .selectLines(4...9))
        // side by side as well: the selection is what the reader meant
        #expect(
            ViewTransition.landing(from: .split, to: .editor, previewSelection: 2...2, caretLine: 7)
                == .selectLines(2...2))
    }

    @Test func withoutASelectionTheEditorLandsAtTheTopOfThePreview() {
        #expect(
            ViewTransition.landing(from: .preview, to: .editor, previewSelection: nil, caretLine: 3) == .topOfPreview)
        // side by side the two scroll together already: nothing moves
        #expect(ViewTransition.landing(from: .split, to: .editor, previewSelection: nil, caretLine: 3) == .none)
    }

    @Test func thePreviewScrollsToTheCursorOfTheEditor() {
        #expect(
            ViewTransition.landing(from: .editor, to: .preview, previewSelection: nil, caretLine: 40)
                == .scrollPreview(toLine: 37))
        #expect(
            ViewTransition.landing(from: .editor, to: .preview, previewSelection: 1...2, caretLine: 1)
                == .scrollPreview(toLine: 0))
    }

    @Test func otherChangesOfModeMoveNothing() {
        let pairs: [(ViewMode, ViewMode)] = [
            (.editor, .split), (.split, .preview), (.preview, .split), (.editor, .editor),
        ]
        for (old, new) in pairs {
            #expect(ViewTransition.landing(from: old, to: new, previewSelection: 1...3, caretLine: 5) == .none)
        }
    }
}

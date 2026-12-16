#if canImport(AppKit)
import AppKit
import Foundation
import Testing

@testable import EditorKit

/// What a double and a triple click select in the editor (docs/04, "Výběr a vstup do editace").
@MainActor @Suite struct ClickSelectionTests {
    private func textView(_ text: String) -> EditorTextView {
        let session = EditorSession(text: text)
        let controller = EditorController(session: session, configuration: EditorConfiguration(), appearance: .light)
        return controller.textView
    }

    @Test func aDoubleClickSelectsTheWord() {
        let view = textView("První slovo druhého řádku\n\nDalší odstavec\n")
        // the index 9 is inside `slovo`
        #expect(view.clickSelection(clickCount: 2, at: 9) == NSRange(location: 6, length: 5))
    }

    @Test func aTripleClickSelectsTheParagraph() {
        let view = textView("První slovo\nDruhý řádek\n\nDalší odstavec\n")
        let range = view.clickSelection(clickCount: 3, at: 14)
        // the line the click is on, with its line break
        #expect(range == NSRange(location: 12, length: 12))
    }

    @Test func aSingleClickSelectsNothing() {
        let view = textView("a\n\nb\n")
        #expect(view.clickSelection(clickCount: 1, at: 0) == nil)
        #expect(view.clickSelection(clickCount: 0, at: 0) == nil)
    }

    @Test func aWordIsSelectedInsideMarkup() {
        let view = textView("Text **tučné** a [[Odkaz]] konec\n")
        #expect(view.clickSelection(clickCount: 2, at: 9) == NSRange(location: 7, length: 5))
    }
}
#endif

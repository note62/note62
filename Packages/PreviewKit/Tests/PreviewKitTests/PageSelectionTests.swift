import Foundation
import Testing

@testable import PreviewKit

/// Selecting in the preview and going from it to the editor, in the real page (docs/04, "Výběr a vstup do editace").
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PageSelectionTests {
    @Test func anOptionClickGoesToTheEditorAndAPlainDoubleClickOnlySelects() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render("Úvod\n\nprvní slovo druhé slovo\n", note: "E.md")
        _ = await harness.js(
            PagePreviewTests.optionClick("document.querySelectorAll('p')[1]")
                + "document.querySelectorAll('p')[0].dispatchEvent(new MouseEvent('dblclick', {bubbles: true})); return 1"
        )
        await harness.sleep(0.2)
        // the pointer is not over the text of a layout-less element: the block, not a word
        #expect(harness.editedAt.map(\.line) == [2], "\(harness.editedAt)")
        #expect(harness.edited.isEmpty, "a double click only selects the word: \(harness.edited)")
    }

    @Test func theSelectionIsReportedAsSourceLinesAndTiedToTheDocument() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let text = "# Nadpis\n\nprvní\ndruhý\n\n- a\n- b\n"
        try await harness.render(text, note: "S.md")
        #expect(harness.controller.selectedLines == nil)
        _ = await harness.js(
            """
            const p = document.querySelector('p');
            const range = document.createRange();
            range.setStart(p.firstChild, 1);
            range.setEnd(document.querySelector('li:last-child').firstChild, 1);
            const selection = window.getSelection();
            selection.removeAllRanges();
            selection.addRange(range);
            return 1
            """)
        await harness.wait { harness.controller.selectedLines != nil }
        #expect(harness.controller.selectedLines == 2...6)
        #expect(harness.controller.selectionMarkdown() == "první\ndruhý\n\n- a\n- b")
        // the text changed: the lines of the old text are not given until the page says them again
        harness.controller.setDocument(text: "nový řádek\n\n" + text, notePath: "S.md")
        #expect(harness.controller.selectedLines == nil)
        await harness.wait { harness.controller.selectedLines != nil }
        #expect(harness.controller.selectedLines == 4...8, "\(String(describing: harness.controller.selectedLines))")
        _ = await harness.js("window.getSelection().removeAllRanges(); return 1")
        await harness.wait { harness.controller.selectedLines == nil }
        #expect(harness.controller.selectedLines == nil)
    }

    @Test func theLinesOfAParagraphWithACommentOverLinesAreTheLinesOfTheSource() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        try await harness.render("before %% hidden\nhidden %% after\nlast\n", note: "C.md")
        _ = await harness.js(
            """
            const p = document.querySelector('p');
            const node = [...p.childNodes].filter((n) => n.nodeType === 3 && n.data.includes('last'))[0];
            const range = document.createRange();
            range.setStart(node, 0);
            range.setEnd(node, 4);
            const selection = window.getSelection();
            selection.removeAllRanges();
            selection.addRange(range);
            return 1
            """)
        await harness.wait { harness.controller.selectedLines != nil }
        #expect(harness.controller.selectedLines == 2...2, "\(String(describing: harness.controller.selectedLines))")
    }
}

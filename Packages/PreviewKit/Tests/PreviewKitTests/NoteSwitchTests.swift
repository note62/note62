import Foundation
import Testing

@testable import PreviewKit

/// Switching to another note: the page never shows the old note next to the new one.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct NoteSwitchTests {
    private func visible(_ controller: PreviewController) -> Bool {
        #if os(macOS)
        controller.webView.alphaValue > 0
        #else
        controller.webView.alpha > 0
        #endif
    }

    @Test func anotherNoteHidesThePageAtOnceAndShowsItWhenDrawn() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("# Stará\n", note: "A.md")
        #expect(visible(harness.controller))

        harness.controller.setDocument(text: "# Nová\n", notePath: "B.md")
        #expect(!visible(harness.controller), "the old note is hidden while the new one is not drawn")
        var waited = 0.0
        while !visible(harness.controller) && waited < 5 {
            await harness.sleep(0.02)
            waited += 0.02
        }
        #expect(visible(harness.controller))
        let heading = await harness.js("return document.querySelector('h1').textContent") as? String
        #expect(heading == "Nová", "the page shows the new note when it is revealed: \(heading ?? "nil")")
    }

    @Test func typingInTheSameNoteDoesNotHideThePage() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("# Stará\n", note: "A.md")
        harness.controller.setDocument(text: "# Stará a víc\n", notePath: "A.md")
        #expect(visible(harness.controller))
        await harness.sleep(0.6)
        let heading = await harness.js("return document.querySelector('h1').textContent") as? String
        #expect(heading == "Stará a víc")
        #expect(visible(harness.controller))
    }

    @Test func findWaitsForTheTextThatWasJustTyped() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("# Stará\n", note: "A.md")
        harness.controller.setDocument(text: "# Stará\n\nnovější slovo\n", notePath: "A.md")
        let found = await harness.controller.find("novější", caseSensitive: false, backwards: false)
        #expect(found, "the search runs on the new text, not on the one before the delay of the update")
        let missing = await harness.controller.find("neexistuje", caseSensitive: false, backwards: false)
        #expect(!missing)
    }

    @Test func aFindPanelDismissedWhileTheTextIsDrawnIsNotShown() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("# Stará\n", note: "A.md")
        var shown: [Int] = []
        harness.controller.setDocument(text: "# Stará a víc\n", notePath: "A.md")
        harness.controller.afterRender { shown.append(1) }
        let dismissed = harness.controller.pendingFind
        harness.controller.dismissFind()
        await dismissed?.value
        harness.controller.afterRender { shown.append(2) }
        await harness.controller.pendingFind?.value
        #expect(shown == [2])
    }

    @Test func findOfAnotherNoteDoesNotTouchTheShownOne() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        _ = try await harness.render("# Stará\n\nslovo\n", note: "B.md")
        let other = await harness.controller.find("slovo", caseSensitive: false, backwards: false, inNote: "A.md")
        #expect(!other, "a search for the note that is not shown is dropped")
        let selection = await harness.js("return String(window.getSelection())") as? String
        #expect(selection == "")
        let same = await harness.controller.find("slovo", caseSensitive: false, backwards: false, inNote: "B.md")
        #expect(same)
    }
}

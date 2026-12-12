import Foundation
import Testing

@testable import PreviewKit

/// The top inset of the page and the first scroll position (docs/09).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct ContentInsetTests {
    @Test func firstBlockStartsAtTheContentInset() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.contentTopInset = 28
        _ = try await harness.render("# Nadpis\n\nOdstavec.\n", note: "A.md")
        // the heading adds no margin of its own: the top of the page is the inset and nothing else
        let top = harness.number(
            await harness.js("return document.querySelector('h1').getBoundingClientRect().top + window.scrollY"))
        #expect(abs(top - 28) < 1, "top of the first block: \(top)")
    }

    @Test func firstRenderIsScrolledBeforeItIsShown() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let chapters = (1...40).map { PagePreviewTests.chapter($0) }.joined(separator: "\n")
        // 7 frontmatter lines, then the content: a line inside the frontmatter keeps the page at the top ...
        harness.controller.scrollWithNextRender(toLine: 3)
        _ = try await harness.render("---\na: 1\nb: 2\nc: 3\nd: 4\ne: 5\n---\n\n" + chapters, note: "B.md")
        #expect(harness.number(await harness.js("return Math.round(window.scrollY)")) == 0)
        // ... and a line of the content is already in place when the render returns
        harness.controller.scrollWithNextRender(toLine: 60)
        _ = try await harness.render("---\na: 1\nb: 2\nc: 3\nd: 4\ne: 5\n---\n\n" + chapters + "\n", note: "B.md")
        #expect(harness.number(await harness.js("return Math.round(window.scrollY)")) > 100)
    }

    @Test func aLaterScrollDropsTheLineQueuedForTheNextRender() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let chapters = (1...40).map { PagePreviewTests.chapter($0) }.joined(separator: "\n")
        let text = "---\na: 1\nb: 2\nc: 3\nd: 4\ne: 5\n---\n\n" + chapters
        _ = try await harness.render(text, note: "B.md")
        // The page shows a document: it is scrolled at once, and the line is queued for a render that may follow ...
        harness.controller.scrollWithNextRender(toLine: 60)
        // ... but the page was moved again, so the next render must not put it back at line 60.
        harness.controller.scroll(toLine: 0)
        _ = try await harness.render(text + "\n", note: "B.md")
        #expect(harness.number(await harness.js("return Math.round(window.scrollY)")) < 100)
    }

    @Test func scrollingBeforeTheFirstRenderQueuesTheNewestLine() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.scrollWithNextRender(toLine: 10)
        harness.controller.scroll(toLine: 60)
        #expect(harness.controller.pendingScrollLine == 60)
    }

    @Test func aScrollOfTheReaderDropsTheQueuedLine() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let chapters = (1...40).map { PagePreviewTests.chapter($0) }.joined(separator: "\n")
        _ = try await harness.render(chapters, note: "B.md")
        harness.controller.scrollWithNextRender(toLine: 60)
        #expect(harness.controller.pendingScrollLine == 60)
        await harness.sleep(PreviewController.scrollEchoWindow + 0.1)
        harness.controller.handle(.scrolled(line: 3))
        #expect(harness.controller.pendingScrollLine == nil)
    }

    @Test func aLineQueuedForTheNextNoteIsNotUsedUpByTheRenderOfThePreviousOne() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        let chapters = (1...40).map { PagePreviewTests.chapter($0) }.joined(separator: "\n")
        // The page records what each update is given.
        _ = await harness.js(
            """
            window.__updates = [];
            const original = window.note62.update;
            window.note62.update = async (payload) => {
              window.__updates.push([payload.notePath, payload.scrollLine ?? null]);
              return await original.call(window.note62, payload);
            };
            return true
            """)
        // Note A is being drawn when the person switches to note B; the editor queues the line of B.
        harness.controller.setDocument(text: chapters, notePath: "A.md")
        for _ in 0..<3 { await Task.yield() }
        harness.controller.setDocument(text: chapters + "\n", notePath: "B.md")
        harness.controller.scrollWithNextRender(toLine: 60)
        var updates: [[Any]] = []
        for _ in 0..<50 {
            await harness.sleep(0.1)
            updates = (await harness.js("return window.__updates") as? [[Any]]) ?? []
            if updates.contains(where: { $0.first as? String == "B.md" }) { break }
        }
        // The render of A ended first and left the line for B: B is drawn at that line.
        let lineOfB = updates.first { $0.first as? String == "B.md" }?.last as? NSNumber
        #expect(lineOfB?.doubleValue == 60, "updates: \(updates)")
    }
}

import Foundation
import Testing

@testable import PreviewKit

/// Another text size under an open note leaves the reader at the same place (iPhone and iPad, docs/09).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct TextSizePlaceTests {
    @Test func theLineAtTheTopStaysWhenTheTextGrows() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.keepsPlaceOnResize = true
        let chapters = (1...40).map { PagePreviewTests.chapter($0) }.joined(separator: "\n")
        _ = try await harness.render(chapters, note: "B.md")
        harness.controller.scroll(toLine: 60)
        await harness.sleep(0.3)
        let before = await harness.controller.firstVisibleLine() ?? .nan
        let top = harness.number(await harness.js("return window.scrollY"))

        harness.controller.fontSize = 47
        await harness.sleep(0.5)

        let after = await harness.controller.firstVisibleLine() ?? .nan
        #expect(harness.number(await harness.js("return window.scrollY")) > top)
        #expect(abs(after - before) < 1, "line before \(before), after \(after)")
    }

    @Test func aPageAtItsTopStaysAtTheTop() async throws {
        let harness = try await PageHarness.make()
        defer { harness.cleanup() }
        harness.controller.keepsPlaceOnResize = true
        let chapters = (1...40).map { PagePreviewTests.chapter($0) }.joined(separator: "\n")
        _ = try await harness.render(chapters, note: "B.md")

        harness.controller.fontSize = 47
        await harness.sleep(0.5)

        #expect(harness.number(await harness.js("return window.scrollY")) == 0)
    }
}

import Foundation
import Testing

@testable import MarkdownKit

private func blocks(_ text: String) -> [ClosedRange<Int>] { MarkdownDocument(text).blockIDs.map(\.blockLines) }

@Test func blockRangeStopsAtContainerBoundaries() {
    // A list item or a quote, then a line that does not continue it: lazy continuation of its paragraph.
    #expect(blocks("- first\nSecond ^id") == [0...1])
    #expect(blocks("> quote\nSecond ^id") == [0...1])
    // After a blank line it is a paragraph outside of them.
    #expect(blocks("- first\n\nSecond ^id") == [2...2])
    #expect(blocks("> quote\n\nSecond ^id") == [2...2])
    // Paragraph, then a quote or a list item.
    #expect(blocks("para\n> quote ^id") == [1...1])
    #expect(blocks("para\n- item ^id") == [1...1])
    // Paragraph inside a list item (continuation lines are indented).
    #expect(blocks("- first\n  second ^id") == [0...1])
    #expect(blocks("- a\n- b\n  more ^id") == [1...2])
    #expect(blocks("- a\n\n  second paragraph ^id") == [2...2])
    // The item itself, nested items, a task.
    #expect(blocks("- a ^id") == [0...0])
    #expect(blocks("- a\n  - b ^id") == [1...1])
    #expect(blocks("- [ ] task ^id") == [0...0])
    // A paragraph of several lines, in a quote, in a quote in a list.
    #expect(blocks("one\ntwo\nthree ^id") == [0...2])
    #expect(blocks("> one\n> two ^id") == [0...1])
    #expect(blocks("- > one\n  > two ^id") == [0...1])
    #expect(blocks("> a\n> > b\n> > c ^id") == [1...2])
    // Heading and table rows end a block.
    #expect(blocks("# Head\ntext ^id") == [1...1])
    // A line after a table is another row (GFM), a table has no block ID; after a blank line it is a paragraph.
    #expect(blocks("| a | b |\n| - | - |\n| c | d |\ntext ^id").isEmpty)
    #expect(blocks("| a | b |\n| - | - |\n| c | d |\n\ntext ^id") == [4...4])
    #expect(blocks("```\ncode\n```\ntext ^id") == [3...3])
    #expect(blocks("%% c %%\ntext ^id") == [0...1])
}

@Test func calloutEndsWithItsContainer() {
    func lines(_ text: String) -> [ClosedRange<Int>] { MarkdownDocument(text).callouts.map(\.location.lines) }
    // The next list item and a quote after the paragraph that follows are not part of the callout.
    #expect(lines("- > [!tip] A\n  > body\n- > plain quote\n") == [0...1])
    #expect(lines("> [!note] A\n> body\n\ntext\n> other") == [0...1])
    // A line that is lazy text of the paragraph stays in the callout.
    #expect(lines("> [!note] A\n> body\ntext\n> other") == [0...3])
    #expect(lines("> [!note] A\n>\n> body\n\n> [!tip] B") == [0...2, 4...4])
    #expect(lines("- a\n  > [!note] A\n  > body\n- b\n  > x") == [1...2])
    #expect(lines("> > [!note] A\n> > body\n>\n> outer\n") == [0...1])
    #expect(lines("> > [!note] A\n> > body\n> lazy\n") == [0...2])
}

@Test func blockRangeNeverCrossesAContainer() {
    let parts = [
        "- ", "  ", "> ", ">", "\n", "\n", "\n", "text ", "x ^id", " ^id", "# ", "1. ", "- [ ] ", "```\n", "| a | b |",
        "| - | - |",
        "\r\n", "    ", "[!note] ", "%%",
    ]
    var rng = SplitMix64(state: 77)
    for round in 0..<1_500 {
        var text = ""
        for _ in 0..<Int.random(in: 1...25, using: &rng) { text += parts.randomElement(using: &rng) ?? "" }
        let document = MarkdownDocument(text)
        let infos = MarkdownTokenizer(text).lineInfos
        for block in document.blockIDs {
            let range = block.blockLines
            #expect(range.upperBound == block.location.line, "round \(round)")
            for line in range.dropFirst() {
                // Every further line is a paragraph line of the same containers as the line before it.
                #expect(infos[line].continuesParagraph, "round \(round): \(text.debugDescription)")
                #expect(infos[line].matched == infos[line - 1].stackDepth, "round \(round): \(text.debugDescription)")
                #expect(infos[line - 1].kind == .text, "round \(round): \(text.debugDescription)")
            }
        }
        for callout in document.callouts {
            #expect(callout.location.lines.upperBound < infos.count)
            for line in callout.location.lines.dropFirst() {
                #expect(infos[line].matched >= infos[callout.location.line].stackDepth, "round \(round)")
            }
        }
    }
}

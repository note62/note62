import Testing

@testable import SharedUI

@Suite struct TreeSelectionTests {
    private let rows = ["A", "A/x.md", "A/y.md", "B.md", "C", "C/z.md", "D.md"]

    @Test func aPlainClickSelectsOneItemAndDropsTheRest() {
        var selection = TreeSelection(single: "A")
        selection.toggle("B.md")
        selection.select("D.md")
        #expect(selection.paths == ["D.md"])
        #expect(selection.cursor == "D.md")
    }

    @Test func commandClickAddsAndRemoves() {
        var selection = TreeSelection(single: "A")
        selection.toggle("B.md")
        selection.toggle("D.md")
        #expect(selection.paths == ["A", "B.md", "D.md"])
        selection.toggle("B.md")
        #expect(selection.paths == ["A", "D.md"])
        #expect(selection.cursor == "B.md")
    }

    @Test func shiftClickSelectsTheRangeFromTheAnchorInVisibleOrder() {
        var selection = TreeSelection(single: "A/y.md")
        selection.extend(to: "C", visible: rows)
        #expect(selection.paths == ["A/y.md", "B.md", "C"])
        // The range follows the anchor, so a later click above it flips the range.
        selection.extend(to: "A/x.md", visible: rows)
        #expect(selection.paths == ["A/x.md", "A/y.md"])
        #expect(selection.anchor == "A/y.md")
    }

    @Test func shiftArrowsGrowAndShrinkTheRange() {
        var selection = TreeSelection(single: "B.md")
        selection.extend(by: 1, visible: rows)
        selection.extend(by: 1, visible: rows)
        #expect(selection.paths == ["B.md", "C", "C/z.md"])
        selection.extend(by: -1, visible: rows)
        #expect(selection.paths == ["B.md", "C"])
        selection.extend(by: -1, visible: rows)
        selection.extend(by: -1, visible: rows)
        #expect(selection.paths == ["A/y.md", "B.md"])
    }

    @Test func theRangeStopsAtTheEndsOfTheList() {
        var selection = TreeSelection(single: "D.md")
        selection.extend(by: 1, visible: rows)
        #expect(selection.paths == ["D.md"])
        var none = TreeSelection()
        none.extend(by: -1, visible: rows)
        #expect(none.paths == ["D.md"])
    }

    @Test func aRangeWithoutAVisibleAnchorStartsAtTheCursor() {
        var selection = TreeSelection(single: "gone.md")
        selection.extend(to: "B.md", visible: rows)
        #expect(selection.paths == ["B.md"])
    }

    @Test func escapeClears() {
        var selection = TreeSelection(single: "A")
        selection.toggle("B.md")
        selection.clear()
        #expect(selection.isEmpty && selection.cursor == nil)
    }

    @Test func theSelectionFollowsMovesAndForgetsWhatIsGone() {
        var selection = TreeSelection(single: "A/x.md")
        selection.toggle("B.md")
        selection.remap { $0 == "A/x.md" ? "Z/x.md" : $0 }
        #expect(selection.paths == ["Z/x.md", "B.md"])
        selection.prune { $0 != "B.md" }
        #expect(selection.paths == ["Z/x.md"])
        #expect(selection.cursor == nil)
        selection.remove(under: "Z")
        #expect(selection.isEmpty)
    }

    @Test func aFolderAndWhatIsInsideItCountAsTheFolder() {
        let paths: Set = ["C/z.md", "A", "A/x.md", "D.md", "Ab.md"]
        #expect(TreeSelection.topLevel(paths, ordered: rows) == ["A", "C/z.md", "D.md", "Ab.md"])
    }
}

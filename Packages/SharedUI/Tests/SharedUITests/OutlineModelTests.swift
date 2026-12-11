import Testing

@testable import SharedUI

@MainActor
@Suite struct OutlineModelTests {
    @Test func listsTheHeadingsWithLevelsAndLines() {
        let items = OutlineModel.items(in: "# One\n\ntext\n\n## Two\n\n### Three\n")
        #expect(items.map(\.title) == ["One", "Two", "Three"])
        #expect(items.map(\.level) == [1, 2, 3])
        #expect(items.map(\.line) == [0, 4, 6])
    }

    @Test func ignoresCodeFrontmatterAndEmptyHeadings() {
        let text = """
            ---
            title: x
            ---
            # Real

            ```
            # not a heading
            ```

            #
            ## Second
            """
        #expect(OutlineModel.items(in: text).map(\.title) == ["Real", "Second"])
    }

    @Test func showsTheTextWithoutMarkup() {
        let items = OutlineModel.items(
            in: "# **Bold** and `code`\n## See [[Other|the other]] and [link](https://x.y)\n")
        #expect(items.map(\.title) == ["Bold and code", "See the other and link"])
    }

    @Test func theCurrentSectionFollowsTheLine() {
        let model = OutlineModel()
        model.update(text: "intro\n\n# One\n\ntext\n\n## Two\n\nmore\n")
        model.currentLine = 0
        #expect(model.current == nil)
        model.currentLine = 2
        #expect(model.current?.title == "One")
        model.currentLine = 5
        #expect(model.current?.title == "One")
        model.currentLine = 6
        #expect(model.current?.title == "Two")
        model.currentLine = 99
        #expect(model.current?.title == "Two")
    }

    @Test func updatingFollowsTheText() {
        let model = OutlineModel()
        model.update(text: "## A\n")
        #expect(model.baseLevel == 2)
        model.update(text: "## A\n# B\n")
        #expect(model.items.count == 2)
        #expect(model.baseLevel == 1)
        model.update(text: "plain\n")
        #expect(model.items.isEmpty)
    }
}

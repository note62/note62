import Foundation
import Testing

@testable import SharedUI

/// The answer of the agent as blocks (docs/08): lists must not stay as paragraphs that start with "- ".
@Suite struct AgentMarkdownTests {
    private func items(_ texts: [String]) -> [AgentMarkdownList.Item] {
        texts.map { AgentMarkdownList.Item(text: $0, children: []) }
    }

    @Test func aParagraphThenABlankLineThenABulletListIsAParagraphAndAList() {
        let text = """
            Vidím lokální složku **Note62 ukázka**. Je v ní pět …

            - [Vítej.md](note62://a) je úvodní poznámka
            - [Zahrada.md](note62://b) obsahuje tabulku
            - [Deník z 11. prosince](note62://c) obsahuje úkoly

            U zamčených poznámek vidím názvy `Deník/…` …
            """
        let blocks = AgentMarkdown.blocks(text)
        #expect(blocks.count == 3)
        #expect(blocks[0] == .paragraph("Vidím lokální složku **Note62 ukázka**. Je v ní pět …"))
        #expect(
            blocks[1]
                == .list(
                    AgentMarkdownList(
                        isOrdered: false, start: 0,
                        items: items([
                            "[Vítej.md](note62://a) je úvodní poznámka",
                            "[Zahrada.md](note62://b) obsahuje tabulku",
                            "[Deník z 11. prosince](note62://c) obsahuje úkoly",
                        ]))))
        #expect(blocks[2] == .paragraph("U zamčených poznámek vidím názvy `Deník/…` …"))
    }

    @Test func aListRightAfterAParagraphLineWithoutABlankLineIsStillAList() {
        let blocks = AgentMarkdown.blocks("Soubory:\n- A\n- B")
        #expect(
            blocks == [
                .paragraph("Soubory:"), .list(AgentMarkdownList(isOrdered: false, start: 0, items: items(["A", "B"]))),
            ])
    }

    @Test func numberedListsKeepTheirFirstNumber() {
        let blocks = AgentMarkdown.blocks("1. one\n2. two\n3) three")
        #expect(blocks == [.list(AgentMarkdownList(isOrdered: true, start: 1, items: items(["one", "two", "three"])))])
        let later = AgentMarkdown.blocks("3. three\n4. four")
        #expect(later == [.list(AgentMarkdownList(isOrdered: true, start: 3, items: items(["three", "four"])))])
    }

    @Test func nestedItemsBelongToTheItemAbove() {
        let text = "- fruit\n  - apple\n  - pear\n    1. green\n    2. yellow\n- vegetables"
        let blocks = AgentMarkdown.blocks(text)
        let numbers = AgentMarkdownBlock.list(
            AgentMarkdownList(isOrdered: true, start: 1, items: items(["green", "yellow"])))
        let inner = AgentMarkdownBlock.list(
            AgentMarkdownList(
                isOrdered: false, start: 0,
                items: [
                    AgentMarkdownList.Item(text: "apple", children: []),
                    AgentMarkdownList.Item(text: "pear", children: [numbers]),
                ]))
        let expected = AgentMarkdownBlock.list(
            AgentMarkdownList(
                isOrdered: false, start: 0,
                items: [
                    AgentMarkdownList.Item(text: "fruit", children: [inner]),
                    AgentMarkdownList.Item(text: "vegetables", children: []),
                ]))
        #expect(blocks == [expected])
    }

    @Test func aBlankLineBetweenItemsKeepsTheListAndATextAfterItEndsIt() {
        let blocks = AgentMarkdown.blocks("- a\n\n- b\n\nDone.")
        #expect(
            blocks == [
                .list(AgentMarkdownList(isOrdered: false, start: 0, items: items(["a", "b"]))), .paragraph("Done."),
            ])
    }

    @Test func aContinuationLineBelongsToTheItem() {
        let blocks = AgentMarkdown.blocks("- first line\n  second line\n- next")
        #expect(
            blocks == [
                .list(AgentMarkdownList(isOrdered: false, start: 0, items: items(["first line\nsecond line", "next"])))
            ])
    }

    @Test func fencedCodeKeepsItsLinesAndIsNotReadAsAList() {
        let blocks = AgentMarkdown.blocks("Run:\n\n```sh\n- not a list\nls -la\n```\nThen stop.")
        #expect(
            blocks == [
                .paragraph("Run:"), .code(language: "sh", text: "- not a list\nls -la", isClosed: true),
                .paragraph("Then stop."),
            ])
    }

    @Test func codeInsideAnItemBelongsToTheItem() {
        let blocks = AgentMarkdown.blocks("1. Install\n   ```\n   make\n   ```\n2. Run")
        let code = AgentMarkdownBlock.code(language: nil, text: "make", isClosed: true)
        #expect(
            blocks == [
                .list(
                    AgentMarkdownList(
                        isOrdered: true, start: 1,
                        items: [
                            AgentMarkdownList.Item(text: "Install", children: [code]),
                            AgentMarkdownList.Item(text: "Run", children: []),
                        ]))
            ])
    }

    @Test func headingsAndRules() {
        let blocks = AgentMarkdown.blocks("## Result ##\ntext\n\n---\n#hashtag")
        #expect(blocks == [.heading(level: 2, text: "Result"), .paragraph("text"), .rule, .paragraph("#hashtag")])
    }

    @Test func textThatLooksLikeAMarkerButIsNotStaysAParagraph() {
        #expect(AgentMarkdown.blocks("**bold** start") == [.paragraph("**bold** start")])
        #expect(AgentMarkdown.blocks("*italic* start") == [.paragraph("*italic* start")])
        #expect(AgentMarkdown.blocks("-5 degrees") == [.paragraph("-5 degrees")])
        #expect(AgentMarkdown.blocks("1.5 kg") == [.paragraph("1.5 kg")])
        // A number that is not 1 does not interrupt a sentence.
        #expect(
            AgentMarkdown.blocks("It happened in\n2026. Then more") == [.paragraph("It happened in\n2026. Then more")])
    }

    // MARK: Streaming

    @Test func everyPrefixOfAnAnswerGivesBlocksAndTheWholeGivesTheSameAsOneChunk() {
        let text = "Intro **x**\n\n- [A](a) one\n  - nested\n- B\n\n1. first\n2. second\n\n```\ncode\n```\nEnd"
        let whole = AgentMarkdown.blocks(text)
        var prefix = ""
        for character in text {
            prefix.append(character)
            _ = AgentMarkdown.blocks(prefix)
        }
        #expect(AgentMarkdown.blocks(prefix) == whole)
    }

    @Test func aHalfWrittenItemAndALoneMarkerAreSensible() {
        let half = AgentMarkdown.blocks("Soubory:\n\n- [Vít")
        #expect(
            half == [
                .paragraph("Soubory:"), .list(AgentMarkdownList(isOrdered: false, start: 0, items: items(["[Vít"]))),
            ])
        let lone = AgentMarkdown.blocks("- a\n-")
        #expect(lone == [.list(AgentMarkdownList(isOrdered: false, start: 0, items: items(["a", ""])))])
        #expect(AgentMarkdown.blocks("") == [])
    }

    @Test func anOpenFenceIsCodeUntilItClosesAndSaysSo() {
        let open = AgentMarkdown.blocks("Look:\n```swift\nlet a = 1\nlet b")
        #expect(open == [.paragraph("Look:"), .code(language: "swift", text: "let a = 1\nlet b", isClosed: false)])
        let closed = AgentMarkdown.blocks("Look:\n```swift\nlet a = 1\nlet b\n```")
        #expect(closed == [.paragraph("Look:"), .code(language: "swift", text: "let a = 1\nlet b", isClosed: true)])
    }

    @Test func windowsLineEndingsAreTheSameAsNewlines() {
        #expect(AgentMarkdown.blocks("- a\r\n- b") == AgentMarkdown.blocks("- a\n- b"))
    }

    // MARK: Inline

    @Test func boldLinksAndCodeInsideABlockAreStillInline() {
        let attributed = AgentMarkdown.inline("[Vítej.md](note62://a) je **důležitá** a `kód`")
        #expect(String(attributed.characters) == "Vítej.md je důležitá a kód")
        let links = attributed.runs.compactMap(\.link)
        #expect(links.map(\.absoluteString) == ["note62://a"])
        #expect(attributed.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        #expect(attributed.runs.contains { $0.inlinePresentationIntent?.contains(.code) == true })
    }

    @Test func lineBreaksInsideAParagraphAreKept() {
        #expect(String(AgentMarkdown.inline("one\ntwo").characters) == "one\ntwo")
    }

    @Test func aParagraphAfterTheCodeOfAnItemStaysAfterTheCode() {
        let blocks = AgentMarkdown.blocks(
            "1. Run this:\n   ```make\n   make test\n   ```\n   Then check the result.\n2. Done")
        let code = AgentMarkdownBlock.code(language: "make", text: "make test", isClosed: true)
        #expect(
            blocks == [
                .list(
                    AgentMarkdownList(
                        isOrdered: true, start: 1,
                        items: [
                            AgentMarkdownList.Item(
                                text: "Run this:", children: [code, .paragraph("Then check the result.")]),
                            AgentMarkdownList.Item(text: "Done", children: []),
                        ]))
            ])
    }

    @Test func linesAfterTheCodeFormOneParagraphAndAQuoteAfterItStaysInOrder() {
        let blocks = AgentMarkdown.blocks("- Step\n  ```\n  x\n  ```\n  first\n  second\n  > quoted")
        let code = AgentMarkdownBlock.code(language: nil, text: "x", isClosed: true)
        #expect(
            blocks == [
                .list(
                    AgentMarkdownList(
                        isOrdered: false, start: 0,
                        items: [
                            AgentMarkdownList.Item(
                                text: "Step", children: [code, .paragraph("first\nsecond\n> quoted")])
                        ]))
            ])
    }

    @Test func aNestedListAfterTheCodeComesAfterIt() {
        let blocks = AgentMarkdown.blocks("- a\n  ```\n  c\n  ```\n  - b")
        let code = AgentMarkdownBlock.code(language: nil, text: "c", isClosed: true)
        let nested = AgentMarkdownBlock.list(
            AgentMarkdownList(isOrdered: false, start: 0, items: items(["b"])))
        guard case .list(let list)? = blocks.first else {
            Issue.record("not a list")
            return
        }
        #expect(blocks.count == 1)
        #expect(list.items.count == 1)
        #expect(list.items[0].children == [code, nested])
    }

    @Test func codeAfterANestedItemBelongsToTheOuterItemAndComesAfterTheNestedList() {
        let blocks = AgentMarkdown.blocks("- a\n  - b\n  ```\n  c\n  ```")
        let nested = AgentMarkdownBlock.list(
            AgentMarkdownList(isOrdered: false, start: 0, items: items(["b"])))
        let code = AgentMarkdownBlock.code(language: nil, text: "c", isClosed: true)
        #expect(
            blocks == [
                .list(
                    AgentMarkdownList(
                        isOrdered: false, start: 0,
                        items: [AgentMarkdownList.Item(text: "a", children: [nested, code])]))
            ])
    }

    @Test func everyPrefixOfAnItemWithCodeAndTextGivesBlocks() {
        let text = "1. Run:\n   ```sh\n   ls\n   ```\n   Then:\n   - x\n2. End"
        for count in 0...text.count { _ = AgentMarkdown.blocks(String(text.prefix(count))) }
        #expect(AgentMarkdown.blocks(text).count == 1)
    }

    @Test func closingHashesNeedASpaceBeforeThem() {
        #expect(AgentMarkdown.blocks("## C#") == [.heading(level: 2, text: "C#")])
        #expect(AgentMarkdown.blocks("# F# and C# ##") == [.heading(level: 1, text: "F# and C#")])
        #expect(AgentMarkdown.blocks("## C\\#") == [.heading(level: 2, text: "C\\#")])
        #expect(AgentMarkdown.blocks("## Title ###   ") == [.heading(level: 2, text: "Title")])
        #expect(AgentMarkdown.blocks("### ###") == [.heading(level: 3, text: "")])
    }

    @Test func aFenceRightAfterTheMarkerOfAnItemStartsItsCode() {
        let blocks = AgentMarkdown.blocks("- ```sh\n  make test\n  ```\n- Next step\n\nThe end.")
        let code = AgentMarkdownBlock.code(language: "sh", text: "make test", isClosed: true)
        #expect(
            blocks == [
                .list(
                    AgentMarkdownList(
                        isOrdered: false, start: 0,
                        items: [
                            AgentMarkdownList.Item(text: "", children: [code]),
                            AgentMarkdownList.Item(text: "Next step", children: []),
                        ])),
                .paragraph("The end."),
            ])
    }

    @Test func aFenceAfterANumberedMarkerAndAnOpenOneAreCodeToo() {
        let numbered = AgentMarkdown.blocks("1. ```\n   x\n   ```\n2. y")
        let code = AgentMarkdownBlock.code(language: nil, text: "x", isClosed: true)
        #expect(
            numbered == [
                .list(
                    AgentMarkdownList(
                        isOrdered: true, start: 1,
                        items: [
                            AgentMarkdownList.Item(text: "", children: [code]),
                            AgentMarkdownList.Item(text: "y", children: []),
                        ]))
            ])
        let open = AgentMarkdown.blocks("- ```sh\n  make")
        #expect(
            open == [
                .list(
                    AgentMarkdownList(
                        isOrdered: false, start: 0,
                        items: [
                            AgentMarkdownList.Item(
                                text: "", children: [.code(language: "sh", text: "make", isClosed: false)])
                        ]))
            ])
    }

    @Test func aParagraphAfterABlankLineBelongsToTheParentItemNotTheEndOfTheList() {
        let blocks = AgentMarkdown.blocks("- Parent\n  - Child\n\n  Parent continues\n- Next")
        let nested = AgentMarkdownBlock.list(AgentMarkdownList(isOrdered: false, start: 0, items: items(["Child"])))
        #expect(
            blocks == [
                .list(
                    AgentMarkdownList(
                        isOrdered: false, start: 0,
                        items: [
                            AgentMarkdownList.Item(text: "Parent", children: [nested, .paragraph("Parent continues")]),
                            AgentMarkdownList.Item(text: "Next", children: []),
                        ]))
            ])
    }

    @Test func aBlankLineThenTextAtTheLevelOfNoItemStillEndsTheList() {
        let blocks = AgentMarkdown.blocks("1. One\n   - Child\n\nAfter")
        #expect(blocks.count == 2)
        #expect(blocks.last == .paragraph("After"))
    }

    @Test func aParagraphAfterABlankLineAndCodeIsAParagraphOfTheItemInOrder() {
        let blocks = AgentMarkdown.blocks("1. Run\n   ```\n   x\n   ```\n\n   Then wait\n2. Done")
        let code = AgentMarkdownBlock.code(language: nil, text: "x", isClosed: true)
        guard case .list(let list)? = blocks.first else {
            Issue.record("not a list")
            return
        }
        #expect(blocks.count == 1)
        #expect(list.items.map(\.text) == ["Run", "Done"])
        #expect(list.items[0].children == [code, .paragraph("Then wait")])
    }

    @Test func anIndentedHeadingBelongsToTheItemAndTheListGoesOn() {
        let blocks = AgentMarkdown.blocks("1. First\n\n   ### Details\n\n   explanation\n2. Second")
        guard case .list(let list)? = blocks.first else {
            Issue.record("not a list")
            return
        }
        #expect(blocks.count == 1)
        #expect(list.items.map(\.text) == ["First", "Second"])
        #expect(list.items[0].children == [.heading(level: 3, text: "Details"), .paragraph("explanation")])
    }

    @Test func aRuleUnderAnItemStaysInItAndAHeadingAtTheEdgeEndsTheList() {
        let inside = AgentMarkdown.blocks("- a\n  ---\n- b")
        guard case .list(let list)? = inside.first else {
            Issue.record("not a list")
            return
        }
        #expect(inside.count == 1)
        #expect(list.items[0].children == [.rule])
        #expect(list.items.count == 2)
        let edge = AgentMarkdown.blocks("- a\n# Title\n- b")
        #expect(edge.count == 3)
        #expect(edge[1] == .heading(level: 1, text: "Title"))
    }
}

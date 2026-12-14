import EditorKit
import Testing

@testable import SharedUI

@Suite struct TaskTextPartsTests {
    @Test func aWikilinkIsShownByItsNameAndOpensItsTarget() {
        let parts = TaskTextParts.parts(of: "test [[Untitled.mermaid]] now") { _ in true }
        #expect(parts.map(\.text) == ["test ", "Untitled.mermaid", " now"])
        #expect(parts[1].link?.target == "Untitled.mermaid")
        #expect(parts[0].link == nil && parts[2].link == nil)
    }

    @Test func labelsOfAliasesHeadingsAndMarkdownLinks() {
        let parts = TaskTextParts.parts(of: "[[Plan|the plan]] [[Plan#Goals]] [notes](Notes.md) [[Diary.md]]") { _ in
            true
        }
        #expect(parts.filter(\.isLink).map(\.text) == ["the plan", "Plan › Goals", "notes", "Diary"])
    }

    @Test func aLinkThatPointsNowhereIsItsLabelOnly() {
        let parts = TaskTextParts.parts(of: "call [[Nobody]]") { _ in false }
        #expect(parts == [TaskTextPart(text: "call "), TaskTextPart(text: "Nobody")])
    }

    @Test func anAddressOpensAsAnAddress() {
        let parts = TaskTextParts.parts(of: "read [docs](https://example.com/a)") { _ in false }
        #expect(parts.last?.text == "docs")
        #expect(parts.last?.url?.absoluteString == "https://example.com/a")
    }

    @Test func textWithoutLinksIsOnePart() {
        #expect(TaskTextParts.parts(of: "buy milk [ ] x") { _ in true }.map(\.text).joined() == "buy milk [ ] x")
        #expect(TaskTextParts.parts(of: "plain") { _ in true } == [TaskTextPart(text: "plain")])
    }
}

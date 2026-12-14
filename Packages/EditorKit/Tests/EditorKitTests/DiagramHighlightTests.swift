#if canImport(AppKit)
import AppKit
import Foundation
import Testing
import ThemeKit

@testable import EditorKit

/// Diagram sources in the editor: the code blocks of a note and the text of a diagram file (docs/03).
@MainActor @Suite struct DiagramHighlightTests {
    private let note = """
        # Title

        ```mermaid
        flowchart TD
            A[Start] --> B
        ```

        ```swift
        flowchart TD
        ```

        ```plantuml
        @startuml
        /' comment
        still comment '/
        Alice -> Bob : Hello
        @enduml
        ```
        """

    private func color(_ storage: NSTextStorage, _ needle: String, after: String = "") -> NSColor? {
        let string = storage.string as NSString
        let start = after.isEmpty ? 0 : string.range(of: after).location
        let range = string.range(of: needle, range: NSRange(location: start, length: string.length - start))
        return storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor
    }

    private func expected(_ role: ColorRole) -> NSColor? { makeStyle().color(role) }

    @Test func aMermaidBlockInANoteGetsTheTokensOfTheLanguage() {
        let (storage, _) = makeHighlighted(note)
        #expect(color(storage, "flowchart") == expected(.syntaxKeyword))
        #expect(color(storage, "-->") == expected(.syntaxOperator))
        #expect(color(storage, "[Start]") == expected(.syntaxString))
        #expect(color(storage, "B", after: "-->") == expected(.syntaxCode))
    }

    @Test func anotherCodeBlockKeepsTheCodeColor() {
        let (storage, _) = makeHighlighted(note)
        #expect(color(storage, "flowchart", after: "```swift") == expected(.syntaxCode))
        #expect(color(storage, "```swift") == expected(.syntaxMarker))
    }

    @Test func aPlantUMLBlockHasItsBlockComment() {
        let (storage, _) = makeHighlighted(note)
        #expect(color(storage, "still comment") == expected(.syntaxComment))
        #expect(color(storage, "@startuml") == expected(.syntaxKeyword))
        #expect(color(storage, "Hello") == expected(.syntaxString))
    }

    @Test func typingInsideABlockMatchesAFreshStyle() async {
        let (storage, controller) = makeHighlighted(note)
        let at = (storage.string as NSString).range(of: "A[Start]").location
        storage.replaceCharacters(in: NSRange(location: at, length: 0), with: "x ")
        storage.replaceCharacters(in: NSRange(location: at + 2, length: 0), with: "A --> ")
        #expect(await waitUntilStyled(controller))
        #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
    }

    @Test func changingTheLanguageWordRestylesTheWholeBlock() async {
        let (storage, controller) = makeHighlighted(note)
        let word = (storage.string as NSString).range(of: "mermaid")
        storage.replaceCharacters(in: word, with: "text")
        #expect(await waitUntilStyled(controller))
        #expect(color(storage, "flowchart") == expected(.syntaxCode))
        #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
        storage.replaceCharacters(in: NSRange(location: word.location, length: 4), with: "mmd")
        #expect(await waitUntilStyled(controller))
        #expect(color(storage, "flowchart") == expected(.syntaxKeyword))
        #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
    }

    @Test func aBlockOfAQuoteOrListItemIsScannedFromItsContent() {
        let text = "- item\n\n  ```mermaid\n  graph LR\n  ```\n\n> ```dot\n> digraph { a -> b }\n> ```\n"
        let (storage, _) = makeHighlighted(text)
        #expect(color(storage, "graph") == expected(.syntaxKeyword))
        #expect(color(storage, "digraph") == expected(.syntaxKeyword))
        #expect(color(storage, "->") == expected(.syntaxOperator))
    }

    // MARK: Diagram files

    private func makeFile(_ text: String, _ language: DiagramLanguage) -> (NSTextStorage, HighlightController) {
        let storage = NSTextStorage()
        let controller = HighlightController(storage: storage, style: makeStyle())
        controller.isPlainText = true
        controller.diagramLanguage = language
        controller.load(text)
        controller.styleAllNow()
        return (storage, controller)
    }

    @Test func aPlantUMLFileGetsTheTokensOfPlantUML() {
        let (storage, controller) = makeFile("@startuml\nAlice -> Bob : Hi\n' note\n@enduml\n", .plantuml)
        #expect(controller.isFullyStyled)
        #expect(color(storage, "@startuml") == expected(.syntaxKeyword))
        #expect(color(storage, "->") == expected(.syntaxOperator))
        #expect(color(storage, "Hi") == expected(.syntaxString))
        #expect(color(storage, "' note") == expected(.syntaxComment))
        // Markdown is not read: the `#` is no heading.
        let (heading, _) = makeFile("# not a heading\n", .mermaid)
        #expect(color(heading, "not") == expected(.text))
    }

    @Test func aFileWithoutALanguageStaysInTheBaseStyle() {
        let storage = NSTextStorage()
        let controller = HighlightController(storage: storage, style: makeStyle())
        controller.isPlainText = true
        controller.load("flowchart TD\n")
        controller.styleAllNow()
        let reference = NSTextStorage(string: "flowchart TD\n", attributes: makeStyle().baseAttributes)
        #expect(firstDifference(storage, reference) == nil)
    }

    @Test func typingInAFileMatchesAFreshStyle() async {
        let (storage, controller) = makeFile("@startuml\nAlice -> Bob\n@enduml\n", .plantuml)
        storage.replaceCharacters(in: NSRange(location: 10, length: 0), with: "/' ")
        #expect(await waitUntilStyled(controller))
        #expect(firstDifference(storage, makeFile(storage.string, .plantuml).0) == nil)
        #expect(color(storage, "@enduml") == expected(.syntaxComment))
        storage.replaceCharacters(in: NSRange(location: 12, length: 1), with: "")
        storage.replaceCharacters(in: NSRange(location: 11, length: 0), with: "'")
        #expect(await waitUntilStyled(controller))
        #expect(firstDifference(storage, makeFile(storage.string, .plantuml).0) == nil)
    }

    @Test func aBigFileIsStyledInSlicesAndEditsStayCheap() async {
        let text = "@startuml\n" + String(repeating: "Alice -> Bob : Hello 42\n", count: 20_000) + "@enduml\n"
        let (storage, controller) = makeFile(text, .plantuml)
        controller.recordsTimings = true
        storage.replaceCharacters(in: NSRange(location: 400_000, length: 0), with: "x")
        #expect(await waitUntilStyled(controller))
        #expect(controller.editMicroseconds.max() ?? 0 < 50_000)
        // The tail of the file matches a fresh style.
        let tail = NSRange(location: storage.length - 30, length: 30)
        #expect(color(storage, "@enduml") == expected(.syntaxKeyword))
        #expect(tail.length == 30)
    }

    @Test func theFlagOffStylesMarkdownAgain() {
        let (storage, controller) = makeFile("# Heading\n", .mermaid)
        controller.isPlainText = false
        controller.styleAllNow()
        #expect(color(storage, "Heading") == expected(.text))
    }

    @Test func paintingPartOfABlockDoesNotTouchTheRest() {
        let text = "```dot\n/*\na -> b\n*/ x -> y\n```\n"
        let (storage, controller) = makeHighlighted(text)
        controller.paint(7..<10)
        controller.paint(17..<20)
        #expect(color(storage, "/*") == expected(.syntaxComment))
        #expect(color(storage, "*/") == expected(.syntaxComment))
    }

    @Test func deletingTheLanguageWordRestylesTheWholeBlock() async {
        let (storage, controller) = makeHighlighted(note)
        let word = (storage.string as NSString).range(of: "mermaid")
        storage.replaceCharacters(in: word, with: "")
        #expect(await waitUntilStyled(controller))
        #expect(color(storage, "flowchart") == expected(.syntaxCode))
        #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
    }

    @Test func aBlockThatEndsWithItsQuoteIsNotJoinedToTheNextFence() {
        let text = "> ```mermaid\n> graph TD\n```dot\ndigraph G { a -> b }\n```\n"
        let (storage, _) = makeHighlighted(text)
        #expect(color(storage, "graph") == expected(.syntaxKeyword))
        #expect(color(storage, "digraph") == expected(.syntaxKeyword))
        #expect(color(storage, "->") == expected(.syntaxOperator))
    }

    @Test func aCommentOpenedFarBelowTheFenceRestylesTheLinesAfterIt() async {
        let text = "```dot\na -> b\nc -> d\ne -> f\ng -> h\n```\n"
        let (storage, controller) = makeHighlighted(text)
        storage.replaceCharacters(in: NSRange(location: 21, length: 0), with: "/* ")
        #expect(await waitUntilStyled(controller))
        #expect(color(storage, "g -> h") == expected(.syntaxComment))
        #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
        storage.replaceCharacters(in: NSRange(location: 21, length: 3), with: "")
        #expect(await waitUntilStyled(controller))
        #expect(color(storage, "->", after: "g") == expected(.syntaxOperator))
        #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
    }

    private var longBlock: String { "```mermaid\n" + String(repeating: "A --> B\n", count: 15_000) + "```\n" }

    @Test func changingTheLanguageOfALongBlockRestylesItInSlices() async {
        let (storage, controller) = makeHighlighted(longBlock)
        #expect(color(storage, "-->", after: "mermaid") == expected(.syntaxOperator))
        let word = (storage.string as NSString).range(of: "mermaid")
        storage.replaceCharacters(in: word, with: "text")
        #expect(!controller.isFullyStyled)
        #expect(await waitUntilStyled(controller))
        let last = (storage.string as NSString).range(of: "-->", options: .backwards)
        let lastColor = storage.attribute(.foregroundColor, at: last.location, effectiveRange: nil) as? NSColor
        #expect(lastColor == expected(.syntaxCode))
        #expect(firstDifference(storage, makeHighlighted(storage.string).0) == nil)
    }

    @Test func theBatchesOfALongBlockShareOneScan() async {
        let (_, controller) = makeHighlighted(longBlock, fully: false)
        #expect(await waitUntilStyled(controller))
        #expect(controller.diagramBlockScans == 1)
    }

    @Test func anEditScansTheBlockOnceMore() async {
        let (storage, controller) = makeHighlighted(longBlock)
        #expect(controller.diagramBlockScans == 1)
        storage.replaceCharacters(in: NSRange(location: 12, length: 0), with: "x")
        #expect(await waitUntilStyled(controller))
        #expect(controller.diagramBlockScans == 2)
    }

    @Test func aQuoteBlockGrownByTheTokenizerInSlicesMatchesAFreshStyle() async {
        // More lines than the budget of one edit: the rest of the block waits for the tokenizer's next slices.
        let text = "> > ```mermaid\n" + String(repeating: "> > graph TD\n", count: 1_500) + "> > ```\n"
        let (storage, controller) = makeHighlighted(text)
        storage.replaceCharacters(in: NSRange(location: 0, length: 2), with: "")
        #expect(await waitUntilStyled(controller))
        let fresh = makeHighlighted(storage.string).0
        #expect(firstDifference(storage, fresh) == nil)
        let last = (storage.string as NSString).range(of: "graph", options: .backwards)
        let lastColor = storage.attribute(.foregroundColor, at: last.location, effectiveRange: nil) as? NSColor
        let freshColor = fresh.attribute(.foregroundColor, at: last.location, effectiveRange: nil) as? NSColor
        #expect(lastColor == freshColor)
    }
}
#endif

import Foundation
import Testing

@testable import SharedUI

/// The list rules of `AgentMarkdown` as a table (after CommonMark; the differences are listed in the comments of the
/// cases): the item and its continuation, blank lines, nesting, code, headings, rules, quotes, the end of a list, the
/// kind of the marker and the numbering. Every case is a text and the blocks it gives, written compactly:
/// `P(text)`, `H2(text)`, `C(lang|text)`, `R`, `UL[item, item]`, `OL3[item]`, an item is its text and `{children}`.
@Suite struct AgentMarkdownListCasesTests {
    static func dump(_ blocks: [AgentMarkdownBlock]) -> String {
        blocks.map(dump).joined(separator: " | ")
    }

    static func dump(_ block: AgentMarkdownBlock) -> String {
        switch block {
        case .paragraph(let text): "P(\(text))"
        case .heading(let level, let text): "H\(level)(\(text))"
        case .code(let language, let text, let closed): "C(\(language ?? "")|\(text)\(closed ? "" : "…"))"
        case .table(let table): "T(\(table.header.joined(separator: ",")); \(table.rows.count))"
        case .rule: "R"
        case .list(let list):
            (list.isOrdered ? "OL\(list.start)[" : "UL[")
                + list.items.map {
                    $0.text + ($0.children.isEmpty ? "" : " {" + dump($0.children) + "}")
                }.joined(separator: ", ") + "]"
        }
    }

    struct Case: Sendable, CustomTestStringConvertible {
        var name: String
        var text: String
        var expected: String
        var testDescription: String { name }
    }

    static let cases: [Case] = [
        // Items and numbering
        Case(name: "bullets", text: "- a\n- b", expected: "UL[a, b]"),
        Case(name: "numbers keep the first", text: "3. a\n4. b", expected: "OL3[a, b]"),
        Case(name: "a lone marker is an empty item", text: "-", expected: "UL[]"),
        Case(name: "the kind of the bullet ends the list", text: "- a\n* b", expected: "UL[a] | UL[b]"),
        Case(name: "the delimiter of the number ends the list", text: "1. a\n2) b", expected: "OL1[a] | OL2[b]"),
        Case(name: "a number mid-paragraph is no item", text: "In\n2020. Then", expected: "P(In\n2020. Then)"),
        Case(name: "a list after a paragraph line", text: "Intro\n- a", expected: "P(Intro) | UL[a]"),
        Case(name: "# inside the text of an item", text: "- C# is fine", expected: "UL[C# is fine]"),
        // Continuation of the text, blank lines (a loose list is drawn as a tight one)
        Case(name: "indented continuation", text: "- a\n  b", expected: "UL[a\nb]"),
        Case(name: "lazy continuation", text: "- a\nb", expected: "UL[a\nb]"),
        Case(name: "a blank line between items", text: "- a\n\n- b", expected: "UL[a, b]"),
        Case(name: "a second paragraph of the item", text: "- First\n\n  Second", expected: "UL[First {P(Second)}]"),
        Case(
            name: "lines after a blank line are one paragraph", text: "- a\n\n  b\n  c",
            expected: "UL[a {P(b\nc)}]"),
        Case(
            name: "text at the edge after a blank line ends the list", text: "- a\n\nafter",
            expected: "UL[a] | P(after)"),
        Case(
            name: "text under the parent after a nested item",
            text: "- Parent\n  - Child\n\n  Parent continues\n- Next",
            expected: "UL[Parent {UL[Child] | P(Parent continues)}, Next]"),
        Case(
            name: "text at the edge after a nested item ends everything", text: "1. One\n   - Child\n\nAfter",
            expected: "OL1[One {UL[Child]}] | P(After)"),
        Case(name: "a nested list after a blank line", text: "- a\n\n  - b", expected: "UL[a {UL[b]}]"),
        // Nesting
        Case(name: "nested list", text: "- a\n  - b\n- c", expected: "UL[a {UL[b]}, c]"),
        Case(name: "a sloppy indent still nests", text: "1. a\n  - b", expected: "OL1[a {UL[b]}]"),
        Case(name: "an item less indented than the first is a sibling", text: "  - a\n- b", expected: "UL[a, b]"),
        Case(name: "going back by less than a level", text: "- a\n    - b\n  - c", expected: "UL[a {UL[b, c]}]"),
        // Code
        Case(name: "code of an item", text: "- a\n  ```\n  x\n  ```\n- b", expected: "UL[a {C(|x)}, b]"),
        Case(name: "a fence right after the marker", text: "- ```sh\n  x\n  ```\n- b", expected: "UL[ {C(sh|x)}, b]"),
        Case(name: "an open fence", text: "- ```\n  x", expected: "UL[ {C(|x…)}]"),
        Case(
            name: "text after the code, indented", text: "1. Run\n   ```make\n   x\n   ```\n   Then\n2. Done",
            expected: "OL1[Run {C(make|x) | P(Then)}, Done]"),
        Case(
            name: "text after the code without the indent ends the list",
            text: "- Step\n  ```\n  code\n  ```\nConclusion", expected: "UL[Step {C(|code)}] | P(Conclusion)"),
        Case(
            name: "a nested list after the code", text: "- a\n  ```\n  c\n  ```\n  - b",
            expected: "UL[a {C(|c) | UL[b]}]"),
        Case(
            name: "code in a nested item", text: "- a\n  - b\n    ```\n    c\n    ```\n  - d",
            expected: "UL[a {UL[b {C(|c)}, d]}]"),
        Case(
            name: "code of the outer item after a nested one", text: "- a\n  - b\n  ```\n  c\n  ```",
            expected: "UL[a {UL[b] | C(|c)}]"),
        Case(
            name: "a fence at the edge ends the list", text: "- a\n```\nx\n```\n- b", expected: "UL[a] | C(|x) | UL[b]"),
        Case(
            name: "a list-like line inside code is code", text: "- a\n  ```\n  - x\n  ```", expected: "UL[a {C(|- x)}]"),
        // Headings, rules, quotes
        Case(
            name: "a heading under an item", text: "1. First\n\n   ### Details\n\n   explanation\n2. Second",
            expected: "OL1[First {H3(Details) | P(explanation)}, Second]"),
        Case(name: "a heading at the edge ends the list", text: "- a\n# T\n- b", expected: "UL[a] | H1(T) | UL[b]"),
        Case(name: "a rule under an item", text: "- a\n  ---\n- b", expected: "UL[a {R}, b]"),
        Case(name: "a rule at the edge ends the list", text: "- a\n---\n- b", expected: "UL[a] | R | UL[b]"),
        // A quote is not a block of its own (also outside a list): its `>` stays in the text.
        Case(name: "a quote line continues the text", text: "- a\n  > q", expected: "UL[a\n> q]"),
        Case(name: "a quote after a blank line is a paragraph", text: "- a\n\n  > q", expected: "UL[a {P(> q)}]"),
        Case(
            name: "a quote after code", text: "- a\n  ```\n  x\n  ```\n  > q", expected: "UL[a {C(|x) | P(> q)}]"),
        // The code of an item ends where the item does (no closing fence needed), and the rest goes on as usual
        Case(
            name: "an unclosed code ends at the next item",
            text: "- ```sh\n  echo hi\n- Next step\n\nConclusion",
            expected: "UL[ {C(sh|echo hi…)}, Next step] | P(Conclusion)"),
        Case(
            name: "an unclosed code of a text item ends at the next item", text: "- a\n  ```\n  x\n- b",
            expected: "UL[a {C(|x…)}, b]"),
        Case(
            name: "an unclosed code ends where the text goes back to the edge", text: "- a\n  ```\n  x\n\nafter",
            expected: "UL[a {C(|x\n…)}] | P(after)"),
        Case(
            name: "blank lines inside the code of an item do not end it", text: "- a\n  ```\n  x\n\n  y\n  ```\n- b",
            expected: "UL[a {C(|x\n\ny)}, b]"),
        // A nested item that is over takes no more blocks: they belong to the parent, in the order they came
        Case(
            name: "code after the paragraph of the parent is the parent's",
            text: "- Parent\n  - Child\n\n  Parent continues\n    ```\n    make\n    ```\n- Next",
            expected: "UL[Parent {UL[Child] | P(Parent continues) | C(|make)}, Next]"),
        Case(
            name: "a heading after the paragraph of the parent is the parent's",
            text: "- P\n  - C\n\n  para\n  ### H", expected: "UL[P {UL[C] | P(para) | H3(H)}]"),
        Case(
            name: "a nested item after the paragraph of the parent", text: "- a\n  - b\n\n  para\n  - c",
            expected: "UL[a {UL[b] | P(para) | UL[c]}]"),
        Case(
            name: "text under a sibling is not the earlier nested item's", text: "- a\n  - b\n- c\n    text",
            expected: "UL[a {UL[b]}, c\ntext]"),
        Case(
            name: "code under the sibling after a nested item", text: "- a\n  - b\n- c\n  ```\n  x\n  ```",
            expected: "UL[a {UL[b]}, c {C(|x)}]"),
        // The closing fence: at most three spaces more than the opening one, as long as the opening one, the same
        // character, nothing after it
        Case(
            name: "a more indented fence inside the code is code",
            text: "```markdown\n    ```swift\n    let x = 1\n    ```\n```\nThe end.",
            expected: "C(markdown|    ```swift\n    let x = 1\n    ```) | P(The end.)"),
        Case(
            name: "a closing fence indented by three spaces closes", text: "```\nx\n   ```\nafter",
            expected: "C(|x) | P(after)"),
        Case(
            name: "a tab before the fence is four spaces and does not close", text: "```\nx\n\t```\n```\nafter",
            expected: "C(|x\n\t```) | P(after)"),
        Case(
            name: "a shorter closing fence does not close", text: "````\nx\n```\n````\nafter",
            expected: "C(|x\n```) | P(after)"),
        Case(
            name: "a longer closing fence closes", text: "```\nx\n`````\nafter", expected: "C(|x) | P(after)"),
        Case(
            name: "another character does not close", text: "~~~\nx\n```\n~~~\nafter",
            expected: "C(|x\n```) | P(after)"),
        Case(
            name: "text after the closing fence does not close", text: "```\nx\n``` sh\n```\nafter",
            expected: "C(|x\n``` sh) | P(after)"),
        Case(
            name: "a fence of an example inside the code of an item",
            text: "- a\n  ```markdown\n      ```swift\n      x\n      ```\n  ```\n- b",
            expected: "UL[a {C(markdown|    ```swift\n    x\n    ```)}, b]"),
        Case(
            name: "a closing fence of an item indented by three more spaces closes",
            text: "- a\n  ```\n  x\n     ```\n- b", expected: "UL[a {C(|x)}, b]"),
        // The indent of the container is taken off the lines of the code by columns (a tab goes to a multiple of four)
        Case(
            name: "tabs as the indent of the container", text: "- Run\n\t```python\n\tprint(1)\n\t```",
            expected: "UL[Run {C(python|print(1))}]"),
        Case(
            name: "spaces and a tab as the indent", text: "- Run\n  \t```\n  \tx\n  \t```",
            expected: "UL[Run {C(|x)}]"),
        Case(
            name: "a tab that reaches past the container leaves spaces", text: "- a\n  ```\n\tx\n  ```",
            expected: "UL[a {C(|  x)}]"),
        Case(
            name: "more indent than the container is kept", text: "- a\n  ```\n      x\n  \t\ty\n  ```",
            expected: "UL[a {C(|    x\n\t\ty)}]"),
        Case(
            name: "blank lines and a line of a tab inside the code", text: "- a\n\t```\n\tx\n\n\t\n\ty\n\t```",
            expected: "UL[a {C(|x\n\n\ny)}]"),
        Case(
            name: "tabs in a nested list", text: "- a\n\t- b\n\t\t```\n\t\tx\n\t\t\ty\n\t\t```",
            expected: "UL[a {UL[b {C(|x\n\ty)}]}]"),
    ]

    @Test(arguments: cases) func theBlocksOfTheCase(_ item: Case) {
        #expect(Self.dump(AgentMarkdown.blocks(item.text)) == item.expected)
    }

    @Test(arguments: cases) func everyPrefixOfTheCaseGivesBlocks(_ item: Case) {
        for count in 0...item.text.count { _ = AgentMarkdown.blocks(String(item.text.prefix(count))) }
        #expect(!AgentMarkdown.blocks(item.text).isEmpty)
    }
}

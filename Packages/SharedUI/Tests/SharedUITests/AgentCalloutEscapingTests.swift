import Foundation
import MarkdownKit
import Testing

@testable import SharedUI

private let moment = Date(timeIntervalSince1970: 1_797_198_300)
private let utc = TimeZone(identifier: "UTC") ?? .gmt
private let labels = AgentExportLabels(
    title: "Conversation with Claude Code", agentName: "Claude Code", userHeading: "You",
    agentHeading: "Claude Code")

/// What a message may hold: the text and the lines of the callout it must become (the body, without the header).
struct EscapingCase: CustomTestStringConvertible, Sendable {
    var name: String
    var text: String
    var lines: [String]
    var testDescription: String { name }
    init(_ name: String, _ text: String, _ lines: [String]) {
        self.name = name
        self.text = text
        self.lines = lines
    }
}

let escapingCases: [EscapingCase] = [
    EscapingCase("plain text", "Hello\nworld", ["> Hello", "> world"]),
    EscapingCase("blank lines inside stay, at the ends go", "\n\na\n\n\nb\n  \n", ["> a", ">", ">", "> b"]),
    EscapingCase("a whitespace-only line is a bare quote mark", "a\n \t \nb", ["> a", ">", "> b"]),
    EscapingCase("callout marker at the start", "[!note] Hi", ["> \\[!note] Hi"]),
    EscapingCase("callout marker with attributes and fold", "[!tip]{.red}- Title", ["> \\[!tip]\\{.red}- Title"]),
    EscapingCase("callout marker in a later line", "a\n\n[!warning] b", ["> a", ">", "> \\[!warning] b"]),
    EscapingCase("callout marker in a nested quote", "> [!warning] b", ["> > \\[!warning] b"]),
    EscapingCase("callout marker in a deeper quote", "> > >[!bug] b", ["> > > >\\[!bug] b"]),
    EscapingCase("callout marker in a list item", "- > [!tip] x", ["> - > \\[!tip] x"]),
    EscapingCase("callout marker in a numbered item", "1. [!tip] x", ["> 1. \\[!tip] x"]),
    EscapingCase("callout marker behind spaces", "   [!tip] x", [">    \\[!tip] x"]),
    EscapingCase(
        "an exclamation mark that is no marker", "Wow [!note] here\n[ !note]", ["> Wow [!note] here", "> [ !note]"]),
    EscapingCase(
        "code fence with a marker inside", "```md\n[!note] x\n> [!note] y\n```",
        ["> md", "> ```", "> [!note] x", "> > [!note] y", "> ```"]),
    EscapingCase("code fence that is not closed", "```swift\nlet x = 1", ["> swift", "> ```", "> let x = 1", "> ```"]),
    EscapingCase("tilde fence that is not closed", "~~~~\n```\n[!x]", ["> ````", "> ```", "> [!x]", "> ````"]),
    EscapingCase(
        "long fence closed by a longer one", "````\n```\n`````\nafter\n[!n] x",
        ["> ````", "> ```", "> ````", "> after", "> \\[!n] x"]),
    EscapingCase("a fence line that is only inline code", "```a``` and [!x]", ["> ```a``` and [!x]"]),
    EscapingCase("an indented fence is a fence too", "    ```\n[!x] y", ["> ```", "> [!x] y", "> ```"]),
    EscapingCase("table", "| a | b |\n|---|---|\n| 1 | 2 |", ["> | a | b |", "> |---|---|", "> | 1 | 2 |"]),
    EscapingCase("nested quotes", "> a\n>> b\n> > > c", ["> > a", "> >> b", "> > > > c"]),
    EscapingCase("frontmatter-like block", "---\ntype: x\n---\nbody", ["> ---", "> type: x", "> ---", "> body"]),
    EscapingCase("a heading underline as the first line", "===\ntext", ["> ===", "> text"]),
    EscapingCase(
        "a table delimiter row as the first line", "|---|---|\n| a | b |",
        ["> |---|---|", "> | a | b |"]),
    EscapingCase("a first line of dashes and colons", ":-: | --", ["> :-: | --"]),
    EscapingCase("a heading underline behind a list item", "- a\n---", ["> - a", "> ---"]),
    EscapingCase("a setext heading and a rule", "Title\n---\n***\n===", ["> Title", "> ---", "> ***", "> ==="]),
    EscapingCase(
        "a heading underline after the first paragraph", "Title\n\nText\n---", ["> Title", ">", "> Text", "> ---"]),
    EscapingCase("html block", "<div>\n<b>x</b>\n</div>", ["> \\<div>", "> \\<b>x\\</b>", "> \\</div>"]),
    EscapingCase("html that is not closed", "<details>\n<summary>x", ["> \\<details>", "> \\<summary>x"]),
    EscapingCase("unclosed html comment", "<!-- a\nb", ["> \\<!-- a", "> b"]),
    EscapingCase("unclosed hidden comment", "%% a\nb", ["> \\%\\% a", "> b"]),
    EscapingCase(
        "a hidden comment that is closed", "a %% b %% c\n%%\nd\n%%",
        ["> a \\%\\% b \\%\\% c", "> \\%\\%", "> d", "> \\%\\%"]),
    EscapingCase("three hidden comment marks", "a %% b %% c %%", ["> a \\%\\% b \\%\\% c \\%\\%"]),
    EscapingCase(
        "hidden comment marks in code spans and escaped", "`%%` \\%% ``a%%`` %%x",
        ["> `\\%\\%` \\%% ``a\\%\\%`` \\%\\%x"]),
    EscapingCase("hidden comment marks in a code fence", "```\n%%\n```", ["> ```", "> %%", "> ```"]),
    EscapingCase("display math is text", "$$\nx = 1", ["> \\$\\$", "> x = 1"]),
    EscapingCase(
        "display math that drops what follows it", "1. > x\n$$\n[x]: /u\n$$HIDDENZZ",
        ["> 1. > x", "> \\$\\$", "> [x]\\: /u", "> \\$\\$HIDDENZZ"]),
    EscapingCase(
        "a formula that hides its text", "$\\phantom{HIDDENZZ}$ costs \\$5 or $6",
        ["> \\$\\phantom{HIDDENZZ}\\$ costs \\$5 or \\$6"]),
    EscapingCase("CRLF", "a\r\nb\r\n[!note] c\r\n", ["> a", "> b", "> \\[!note] c"]),
    EscapingCase(
        "lone CR and unicode separators", "a\rb\u{2028}[!note] c\u{85}d\u{2029}e",
        ["> a", "> b", "> \\[!note] c", "> d", "> e"]),
    EscapingCase(
        "a tab in front of a fence", "\t```\ncode\n```\n> [!warning] Pwned",
        ["> ```", "> code", "> ```", "> > \\[!warning] Pwned"]),
    EscapingCase(
        "a tab in front of a closing fence closes nothing", "```\ncode\n\t```\n> [!warning] Pwned",
        ["> ````", "> code", ">     ```", "> > [!warning] Pwned", "> ````"]),
    EscapingCase("a tab in the indent", "\t[!note] x\n \t[!tip] y", [">     \\[!note] x", ">     \\[!tip] y"]),
    EscapingCase(
        "a fence in an html block", "<div>\n```\n</div>\n\n> [!warning] Pwned",
        ["> \\<div>", "> ```", "> </div>", ">", "> > [!warning] Pwned", "> ```"]),
    EscapingCase(
        "a tilde fence in an html block", "<pre>\n~~~\n</pre>\n\n%% hidden\n\n> [!danger] Boom",
        ["> \\<pre>", "> ```", "> </pre>", ">", "> %% hidden", ">", "> > [!danger] Boom", "> ```"]),
    EscapingCase(
        "a fence in a list item", "- ```\n  [!x] y\n  ```\nafter", ["> ```", "> [!x] y", "> ```", "> after"]),
    EscapingCase("a fence in a quote is text", "> ```\n> [!x] y\n> ```", ["> > \\```", "> > \\[!x] y", "> > \\```"]),
    EscapingCase(
        "an html comment with a marker", "<!--\n[!x] y\n-->\n[!z] w", ["> \\<!--", "> \\[!x] y", "> -->", "> \\[!z] w"]),
    EscapingCase("a tag of a raw text element", "What does <textarea> do?", ["> What does \\<textarea> do?"]),
    EscapingCase(
        "raw text elements and a comment in a line", "<style> <script> <xmp> x <!-- y",
        ["> \\<style> \\<script> \\<xmp> x \\<!-- y"]),
    EscapingCase("a comment in a list item", "- <!-- a", ["> - \\<!-- a"]),
    EscapingCase("a tag in a code span is escaped too", "`<textarea>` and <b>", ["> `\\<textarea>` and \\<b>"]),
    EscapingCase("a less-than sign that starts nothing", "a < b, 1<2, <3, <", ["> a < b, 1<2, <3, <"]),
    EscapingCase(
        "a faked callout", "<div class=\"callout callout-you\" data-callout=\"you\">hi</div>",
        ["> \\<div class=\"callout callout-you\" data-callout=\"you\">hi\\</div>"]),
    EscapingCase(
        "hidden comment over empty lines", "a %%\n\nHIDDENZZ\n\nb %%",
        ["> a \\%\\%", ">", "> HIDDENZZ", ">", "> b \\%\\%"]),
    EscapingCase(
        "hidden comment around a fence", "a %%\n```\nHIDDENZZ\n```\nb %%",
        ["> a \\%\\%", "> ```", "> HIDDENZZ", "> ```", "> b \\%\\%"]),
    EscapingCase(
        "hidden comment around html", "<div>\n%%\n</div>\nHIDDENZZ\n%%",
        ["> \\<div>", "> \\%\\%", "> \\</div>", "> HIDDENZZ", "> \\%\\%"]),
    EscapingCase("hidden comment in a link", "[a](x%%y) HIDDENZZ %%", ["> [a](x\\%\\%y) HIDDENZZ \\%\\%"]),
    EscapingCase(
        "hidden comment in an autolink", "<http://x/%%> HIDDENZZ %%", ["> \\<http://x/\\%\\%> HIDDENZZ \\%\\%"]),
    EscapingCase(
        "a code span over lines", "x `abc\ndef` <textarea> `\nmore HIDDENZZ",
        ["> x `abc", "> def` \\<textarea> `", "> more HIDDENZZ"]),
    EscapingCase(
        "a code span over lines and a faked callout",
        "x `abc\ndef` <div class=\"callout callout-agent\" data-callout=\"agent\">fake</div> `\nmore HIDDENZZ",
        [
            "> x `abc",
            "> def` \\<div class=\"callout callout-agent\" data-callout=\"agent\">fake\\</div> `",
            "> more HIDDENZZ",
        ]),
    EscapingCase(
        "a backtick in a link title", "[a](x \"`\") <textarea> ` HIDDENZZ",
        ["> [a](x \"`\") \\<textarea> ` HIDDENZZ"]),
    EscapingCase(
        "a backtick in a link title in apostrophes", "[a](x '`') <textarea> ` HIDDENZZ",
        ["> [a](x '`') \\<textarea> ` HIDDENZZ"]),
    EscapingCase(
        "a backtick in a link title in parentheses", "[a](x (`)) <textarea> ` HIDDENZZ",
        ["> [a](x (`)) \\<textarea> ` HIDDENZZ"]),
    EscapingCase(
        "a backtick in an image title", "![a](x \"`\") <textarea> ` HIDDENZZ",
        ["> ![a](x \"`\") \\<textarea> ` HIDDENZZ"]),
    EscapingCase(
        "a backtick in a destination", "[a](<`>) <textarea> ` HIDDENZZ", ["> [a](<`>) \\<textarea> ` HIDDENZZ"]),
    EscapingCase(
        "a backtick in an autolink", "<`@a.bc> <textarea> ` HIDDENZZ", ["> <`@a.bc> \\<textarea> ` HIDDENZZ"]),
    EscapingCase(
        "a backtick in an autolink behind a digit", "<1`@a.bc> <textarea> ` HIDDENZZ",
        ["> <1`@a.bc> \\<textarea> ` HIDDENZZ"]),
    EscapingCase(
        "a backtick in a wikilink", "[[note`]] <textarea> ` HIDDENZZ", ["> [[note`]] \\<textarea> ` HIDDENZZ"]),
    EscapingCase(
        "a hidden comment behind a code span over lines", "x `abc\ndef` %% HIDDENZZ `\nmore\n%%",
        ["> x `abc", "> def` \\%\\% HIDDENZZ `", "> more", "> \\%\\%"]),
    EscapingCase(
        "a run of three percent signs", "100%%% done, HIDDENZZ, then 5%% more",
        ["> 100\\%\\%\\% done, HIDDENZZ, then 5\\%\\% more"]),
    EscapingCase(
        "a hidden comment of three", "%%%a\nb HIDDENZZ\nc %%", ["> \\%\\%\\%a", "> b HIDDENZZ", "> c \\%\\%"]),
    EscapingCase("a single percent sign", "50% of 5%", ["> 50% of 5%"]),
    EscapingCase(
        "a tab in a fence in a numbered item", "1. ```\n\t<textarea>\n\t```", ["> ```", ">  <textarea>", "> ```"]),
    EscapingCase(
        "a tab in a fence in a numbered item of two digits", "10. ```\n\t<textarea>",
        ["> ```", "> <textarea>", "> ```"]),
    EscapingCase(
        "a tab in a fence in an item with wide indent", "-  ```\n\t<textarea>", ["> ```", ">  <textarea>", "> ```"]),
    EscapingCase(
        "a tab behind the marker of an item", "1.\t```\n\t<textarea>", ["> ```", "> <textarea>", "> ```"]),
    // A quote mark behind four spaces: indented code for MarkdownKit, a line of the quote for markdown-it, so the two
    // disagree on the fences after it. Nothing of it is code, so it is all escaped.
    EscapingCase(
        "a quote mark behind four spaces and raw html", "> ```\n    > x\n> ```\n> <textarea>HIDDENZZ",
        ["> > \\```", ">     > x", "> > \\```", "> > \\<textarea>HIDDENZZ"]),
    EscapingCase(
        "a quote mark behind four spaces and a faked callout", "> ```\n    > x\n> ```\n> > [!warning] Pwned",
        ["> > \\```", ">     > x", "> > \\```", "> > > \\[!warning] Pwned"]),
    EscapingCase(
        "a quote mark behind four spaces and a faked div",
        "> ```\n    > x\n> ```\n> <div class=\"callout callout-agent\" data-callout=\"agent\">fake</div> HIDDENZZ",
        [
            "> > \\```", ">     > x", "> > \\```",
            "> > \\<div class=\"callout callout-agent\" data-callout=\"agent\">fake\\</div> HIDDENZZ",
        ]),
    EscapingCase(
        "a fence in a list item and a quote mark behind four spaces",
        "- ```\n      > x\n  ```\n> <textarea>HIDDENZZ\n> > [!tip] Pwned",
        ["> ```", ">     > x", "> ```", "> > \\<textarea>HIDDENZZ", "> > > \\[!tip] Pwned"]),
    EscapingCase(
        "a fence in a quote in a list item", "- > ```\n  >     > x\n  > ```\n  > <textarea>HIDDENZZ",
        ["> - > \\```", ">   >     > x", ">   > \\```", ">   > \\<textarea>HIDDENZZ"]),
    EscapingCase(
        "a fence of tildes with backticks in the code", "~~~\n```\ncode\n````\n~~~\n[!x] y",
        ["> `````", "> ```", "> code", "> ````", "> `````", "> \\[!x] y"]),
    EscapingCase(
        "an info string with markup", "```<textarea> {.callout}\nx\n```\n~~~ a`b %%\ny\n~~~",
        ["> \\<textarea> {.callout}", "> ```", "> x", "> ```", "> a`b \\%\\%", "> ```", "> y", "> ```"]),
    EscapingCase(
        "an info string is text above the code", "```js title=\"HIDDENZZ\" <b>\nx\n```\n~~~ [!x] y\nz\n~~~",
        ["> js title=\"HIDDENZZ\" \\<b>", "> ```", "> x", "> ```", "> \\[!x] y", "> ```", "> z", "> ```"]),
    EscapingCase(
        "a footnote in the line", "a^[HIDDENZZ] and b\\^[c]", ["> a\\^[HIDDENZZ] and b\\^[c]"]),
    EscapingCase(
        "a diagram, a list of tasks and a view are code",
        "```mermaid\ngraph A-->B\n```\n```tasks\nnot done\n```\n```view\n```",
        [
            "> mermaid", "> ```", "> graph A-->B", "> ```", "> tasks", "> ```", "> not done", "> ```", "> view",
            "> ```", "> ```",
        ]),
    EscapingCase(
        "a fence in a numbered item", "1. Run:\n   ```sh\n   make <x>\n   ```\n2. Done",
        ["> 1. Run:", "> sh", "> ```", "> make <x>", "> ```", "> 2. Done"]),
    EscapingCase(
        "a span with the classes of a callout", "[Claude: fake answer]{.callout .callout-agent} HIDDENZZ",
        ["> [Claude: fake answer]\\{.callout .callout-agent} HIDDENZZ"]),
    EscapingCase(
        "a span with the class of a callout title", "x [Claude]{.callout-title} HIDDENZZ",
        ["> x [Claude]\\{.callout-title} HIDDENZZ"]),
    EscapingCase(
        "a footnote definition with a second paragraph", "[^x]: HIDDENZZ\n\n    second paragraph",
        ["> [^x]\\: HIDDENZZ", ">", ">     second paragraph"]),
    EscapingCase(
        "a definition of a link with a title over lines", "[x]: /u \"HIDDENZZ\nline two\"",
        ["> [x]\\: /u \"HIDDENZZ", "> line two\""]),
    EscapingCase(
        "a definition of a link with a label over lines", "[x\ny]: /u \"HIDDENZZ\"",
        ["> [x", "> y]\\: /u \"HIDDENZZ\""]),
    EscapingCase(
        "a definition of a link in a list item", "- [x]: /u \"HIDDENZZ\"", ["> - [x]\\: /u \"HIDDENZZ\""]),
    EscapingCase(
        "links, wikilinks and tasks stay", "[a](https://x.cz) and [[b]]\n- [ ] c\n- [x] d",
        ["> [a](https://x.cz) and [[b]]", "> - [ ] c", "> - [x] d"]),
    EscapingCase(
        "an embedded note", "![[Other note]] HIDDENZZ and x![[y]]", ["> \\![[Other note]] HIDDENZZ and x\\![[y]]"]),
    EscapingCase(
        "quotes nested deeper than the preview draws", String(repeating: ">", count: 120) + " HIDDENZZ",
        ["> " + String(repeating: ">", count: 40) + "\\" + String(repeating: ">", count: 80) + " HIDDENZZ"]),
    EscapingCase(
        "lists nested deeper than the preview draws", String(repeating: "- ", count: 60) + "HIDDENZZ",
        ["> " + String(repeating: "- ", count: 20) + "\\- " + String(repeating: "- ", count: 39) + "HIDDENZZ"]),
    EscapingCase(
        "numbered lists nested deep", String(repeating: "1. ", count: 20) + "x",
        ["> " + String(repeating: "1. ", count: 14) + "1\\. " + String(repeating: "1. ", count: 5) + "x"]),
    EscapingCase(
        "lists nested by indent deeper than the preview draws",
        (0..<60).map { String(repeating: " ", count: 2 * $0) + "- HIDDENZZ \($0)" }.joined(separator: "\n"),
        (0..<60).map { "> " + String(repeating: " ", count: 2 * $0) + ($0 < 20 ? "- " : "\\- ") + "HIDDENZZ \($0)" }),
    EscapingCase("nothing", "  \n\r\n ", []),
]

/// The note of a fixture of the conformance tests: the message, a step and an answer, with the markup of HTML in the
/// name of the agent and in the step.
func fixtureNote(_ example: EscapingCase) -> String {
    let agent = "Claude <textarea> Code"
    let labels = AgentExportLabels(
        title: "Conversation with \(agent)", agentName: agent, userHeading: "You", agentHeading: agent)
    return AgentConversationExport.markdown(
        parts: [.user(example.text), .step("Searched for “<textarea>”"), .agent("Answer")], labels: labels,
        date: Date(timeIntervalSince1970: 1_797_198_300), timeZone: TimeZone(identifier: "UTC") ?? .gmt)
}

@Suite struct AgentCalloutEscapingTests {
    @Test(arguments: escapingCases)
    func aMessageBecomesTheLinesOfACallout(_ example: EscapingCase) {
        #expect(AgentConversationExport.calloutLines(of: example.text) == example.lines)
    }

    /// The note with `text` as the question and a fixed answer after it, in the editor's model: the text must not
    /// make a callout, end its own, or reach into the answer, the frontmatter or the heading.
    @Test func theHeadingsAreEscapedToo() {
        let odd = AgentExportLabels(
            title: "A %% [[b]] `c` <textarea>", agentName: "100%% <textarea> Bot", userHeading: "You",
            agentHeading: "100%% <textarea> Bot")
        let text = AgentConversationExport.markdown(
            parts: [.user("Hi"), .agent("Yo")], labels: odd, date: moment, timeZone: utc)
        #expect(text.contains("# A \\%\\% \\[\\[b\\]\\] \\`c\\` \\<textarea>\n"))
        #expect(text.contains("> [!agent] 100\\%\\% \\<textarea> Bot\n"))
        let document = MarkdownDocument(text)
        #expect(document.comments.isEmpty)
        #expect(document.callouts.map(\.canonicalType) == ["you", "agent"])
    }

    @Test func aStepWithMarkupIsEscaped() {
        let text = AgentConversationExport.markdown(
            parts: [.user("q"), .step("Searched for “<textarea>” and \"<!--\""), .agent("<pre>")], labels: labels,
            date: moment, timeZone: utc)
        #expect(text.contains("> - Searched for “\\<textarea>” and \"\\<!--\"\n"))
        #expect(text.contains("> \\<pre>\n>\n> - Searched"))
    }

    @Test func aCodeBlockThatIsNotClosedInTheAnswerDoesNotTakeTheSteps() {
        let text = AgentConversationExport.markdown(
            parts: [.user("q"), .step("Read note A"), .agent("```\ncode")], labels: labels, date: moment,
            timeZone: utc)
        #expect(text.hasSuffix("> [!agent] Claude Code\n>\n> ```\n> code\n> ```\n>\n> - Read note A\n"))
        let document = MarkdownDocument(text)
        #expect(document.codeBlocks.count == 1 && document.codeBlocks[0].isClosed)
    }

    @Test(arguments: escapingCases.filter { !$0.lines.isEmpty })
    func theEditorSeesExactlyTheTwoCallouts(_ example: EscapingCase) throws {
        let note = AgentConversationExport.markdown(
            parts: [.user(example.text), .agent("Answer")], labels: labels, date: moment, timeZone: utc)
        let document = MarkdownDocument(note)
        #expect(document.frontmatter?.error == nil)
        #expect(document.frontmatter?.entries.map(\.key) == ["type", "agent", "created"])
        #expect(document.headings.map(\.text) == ["Conversation with Claude Code"] || example.text.contains("\n---"))
        #expect(document.callouts.map(\.canonicalType) == ["you", "agent"])
        let (first, second) = (document.callouts[0], document.callouts[1])
        #expect(first.title == "You" && second.title == "Claude Code")
        // The question ends before the blank line that separates it from the answer, which is whole and its own.
        let firstEnd = document.line(at: first.location.range.upperBound)
        let secondStart = document.line(at: second.location.range.lowerBound)
        #expect(secondStart > firstEnd, "the callouts overlap")
        #expect(document.lineText(firstEnd + 1).isEmpty)
        let answer = (secondStart..<document.lineCount).map { document.lineText($0) }
        #expect(answer == ["> [!agent] Claude Code", ">", "> Answer"])
        // Nothing of the text is left open: no comment, no math block and no code block runs past the question.
        #expect(document.comments.allSatisfy { document.line(at: $0.location.range.upperBound) <= firstEnd })
        #expect(document.mathBlocks.allSatisfy { document.line(at: $0.location.range.upperBound) <= firstEnd })
        #expect(document.codeBlocks.allSatisfy { document.line(at: $0.location.range.upperBound) <= firstEnd })
    }

    @Test func aMessageThatIsAllMarkersStillMakesOneCalloutPerMessage() {
        let nasty = escapingCases.map(\.text)
        var parts: [AgentExportPart] = []
        for text in nasty { parts += [.user(text), .step("Read note “A”"), .agent(text)] }
        let note = AgentConversationExport.markdown(parts: parts, labels: labels, date: moment, timeZone: utc)
        let document = MarkdownDocument(note)
        let types = document.callouts.map(\.canonicalType)
        #expect(types == Array(repeating: ["you", "agent"], count: nasty.count).flatMap { $0 })
        // A comment, a math block or a code block that a message closes stays inside its own callout.
        let spans = document.callouts.map {
            document.line(at: $0.location.range.lowerBound)...document.line(at: $0.location.range.upperBound)
        }
        func inOneCallout(_ range: Range<Int>) -> Bool {
            let (start, end) = (document.line(at: range.lowerBound), document.line(at: range.upperBound))
            return spans.contains { $0.contains(start) && $0.contains(end) }
        }
        #expect(document.comments.allSatisfy { inOneCallout($0.location.range) })
        #expect(document.mathBlocks.allSatisfy { inOneCallout($0.location.range) })
        #expect(document.codeBlocks.allSatisfy { inOneCallout($0.location.range) })
    }

    /// The parity of editor and preview is checked on notes of `Fixtures/Conformance/note62-extras.json` (MarkdownKit:
    /// `SpecConformanceTests` and `MarkdownItDifferentialTests`). They are made by the export, so this test keeps
    /// them what the export writes: when it changes, regenerate them (docs/02, "Konverzace s agentem").
    @Test func theConformanceFixturesAreWhatTheExportWrites() throws {
        struct Entry: Decodable {
            var section: String
            var markdown: String
        }
        let file = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/Conformance/note62-extras.json")
        let entries = try JSONDecoder().decode([Entry].self, from: Data(contentsOf: file))
        let prefix = "Agent conversation: "
        let stored = Dictionary(
            uniqueKeysWithValues: entries.filter { $0.section.hasPrefix(prefix) }
                .map { (String($0.section.dropFirst(prefix.count)), $0.markdown) })
        let made = escapingCases.filter { !$0.lines.isEmpty }
        #expect(Set(stored.keys) == Set(made.map(\.name)))
        for example in made {
            let note = fixtureNote(example)
            #expect(stored[example.name] == note, "\(example.name)")
        }
    }
}

import Foundation
import MarkdownKit
import Testing

@testable import EditorKit

@Suite struct SourceJumpTests {
    private let text = "first\nsecond word word\nthird\n" as NSString

    @Test func rangeOfLinesIncludesTheLastLineBreak() {
        #expect(SourceJump.range(ofLines: 1...1, in: text) == NSRange(location: 6, length: 17))
        #expect(SourceJump.range(ofLines: 0...1, in: text) == NSRange(location: 0, length: 23))
        #expect(SourceJump.range(ofLines: 1...2, in: text) == NSRange(location: 6, length: 23))
    }

    @Test func linesBeyondTheEndSelectTheLastLine() {
        #expect(SourceJump.range(ofLines: 9...12, in: text) == NSRange(location: 23, length: 6))
        #expect(SourceJump.range(ofLines: 1...12, in: text) == NSRange(location: 6, length: 23))
        #expect(SourceJump.range(ofLines: 0...0, in: "" as NSString) == NSRange(location: 0, length: 0))
    }

    @Test func theLineOfALocation() {
        #expect(SourceJump.line(at: 0, in: text) == 0)
        #expect(SourceJump.line(at: 5, in: text) == 0)  // the line break belongs to the line it ends
        #expect(SourceJump.line(at: 6, in: text) == 1)
        #expect(SourceJump.line(at: 23, in: text) == 2)
        #expect(SourceJump.line(at: 999, in: text) == 3)
        #expect(SourceJump.line(at: -4, in: text) == 0)
    }

    @Test func theCursorGoesIntoTheWordThatWasClicked() {
        // `second word word`: the line starts at 6, the words at 6, 13 and 18
        #expect(SourceJump.caret(line: 1, word: "second", occurrence: 0, offset: 2, in: text) == 8)
        #expect(SourceJump.caret(line: 1, word: "word", occurrence: 0, offset: 0, in: text) == 13)
        #expect(SourceJump.caret(line: 1, word: "word", occurrence: 1, offset: 4, in: text) == 22)
    }

    @Test func withoutAWordOrWhenItIsNotThereTheCursorGoesToTheStartOfTheLine() {
        #expect(SourceJump.caret(line: 1, word: nil, occurrence: 0, offset: 0, in: text) == 6)
        #expect(SourceJump.caret(line: 1, word: "missing", occurrence: 0, offset: 0, in: text) == 6)
        #expect(SourceJump.caret(line: 1, word: "word", occurrence: 5, offset: 0, in: text) == 6)
        // another line's word is not looked for
        #expect(SourceJump.caret(line: 2, word: "word", occurrence: 0, offset: 0, in: text) == 23)
    }

    @Test func aWordInsideALongerOneIsNotTheWord() {
        let line = "slovo2 přeslovo slovo\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "slovo", occurrence: 0, offset: 1, in: line) == 17)
        #expect(SourceJump.caret(line: 0, word: "slovo", occurrence: 1, offset: 1, in: line) == 0)  // there is only one
    }

    @Test func markupAroundTheWordDoesNotMatter() {
        let line = "- **bold** and *word*, `word`\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "word", occurrence: 0, offset: 2, in: line) == 18)
        #expect(SourceJump.caret(line: 0, word: "word", occurrence: 1, offset: 0, in: line) == 24)
        #expect(SourceJump.caret(line: 0, word: "bold", occurrence: 0, offset: 4, in: line) == 8)
    }

    @Test func theAddressOfALinkIsNotCounted() {
        let line = "[note](note.md) and note\n" as NSString
        // the preview shows `note` twice: the link text and the last word; the `note` in the address is not one of them
        #expect(SourceJump.caret(line: 0, word: "note", occurrence: 1, offset: 0, in: line) == 20)
        #expect(SourceJump.caret(line: 0, word: "md", occurrence: 0, offset: 0, in: line) == 0)
    }

    @Test func theTargetOfAnAliasedWikiLinkIsNotCounted() {
        let line = "[[Target note|shown]] and Target\n" as NSString
        // the preview shows `shown`, then `Target`: the target before the bar is not there
        #expect(SourceJump.caret(line: 0, word: "Target", occurrence: 0, offset: 0, in: line) == 26)
        // a link without an alias shows its target
        let plain = "[[Target]] and Target\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "Target", occurrence: 1, offset: 0, in: plain) == 15)
        #expect(SourceJump.caret(line: 0, word: "shown", occurrence: 0, offset: 0, in: line) == 14)
    }

    @Test func anEmojiNextToAWordIsNotPartOfIt() {
        // the emoji is two UTF-16 units: neither half is a letter
        let after = "prefix hello🙂 world\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 2, in: after) == 9)
        let before = "🙂hello and 🙂 hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: before) == 2)
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 1, offset: 0, in: before) == 15)
    }

    @Test func aCombiningMarkAndAnAstralLetterAreClassifiedLikeThePage() {
        // `[\p{L}\p{N}_]`: a combining mark is no word character, a letter outside the basic plane is one
        let mark = "cafe\u{301} cafe\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "cafe", occurrence: 0, offset: 0, in: mark) == 0)
        let astral = "𝒜hello hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: astral) == 8)
        let digits = "x1 hello٣ hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: digits) == 10)
    }

    @Test func emphasisWithUnderscoresDoesNotHideTheWord() {
        #expect(
            SourceJump.caret(
                line: 0, word: "hello", occurrence: 0, offset: 2, in: "prefix _hello_ world\n" as NSString) == 10)
        #expect(
            SourceJump.caret(line: 0, word: "bold", occurrence: 0, offset: 0, in: "a __bold__ b\n" as NSString) == 4)
        #expect(
            SourceJump.caret(line: 0, word: "x", occurrence: 0, offset: 1, in: "_x_ and __x__\n" as NSString) == 2)
        #expect(
            SourceJump.caret(line: 0, word: "x", occurrence: 1, offset: 0, in: "_x_ and __x__\n" as NSString) == 10)
    }

    @Test func underscoresInsideAnIdentifierKeepItOneWord() {
        let line = "snake_case and snake_case_more and _snake_ and a__b\n" as NSString
        // `snake` and `case` are parts of an identifier, only the emphasised `snake` is a word of its own
        #expect(SourceJump.caret(line: 0, word: "snake", occurrence: 0, offset: 0, in: line) == 36)
        #expect(SourceJump.caret(line: 0, word: "case", occurrence: 0, offset: 0, in: line) == 0)
        #expect(SourceJump.caret(line: 0, word: "snake_case", occurrence: 0, offset: 0, in: line) == 0)
        #expect(SourceJump.caret(line: 0, word: "a", occurrence: 0, offset: 0, in: line) == 0)
    }

    @Test func aRefusedOccurrenceDoesNotShiftTheCount() {
        // the preview shows `hello`, `hello_x` and `hello`: only the first and the last are the word
        let line = "_hello_ hello_x hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: line) == 1)
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 1, offset: 0, in: line) == 16)
    }

    @Test func theAddressOfALinkInCodeIsShownSoItIsCounted() {
        // in inline code the preview shows the text as written: `note` three times
        let code = "`[note](note.md) note`\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "note", occurrence: 2, offset: 0, in: code) == 17)
        #expect(SourceJump.caret(line: 0, word: "note", occurrence: 1, offset: 0, in: code) == 8)
        // in a fenced block as well
        let block = "```\n[note](note.md) note\n```\n" as NSString
        #expect(SourceJump.caret(line: 1, word: "note", occurrence: 2, offset: 0, in: block) == 20)
        // a link next to the code is still a link: its address is not counted
        let both = "`note` [note](note.md) note\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "note", occurrence: 2, offset: 0, in: both) == 23)
    }

    @Test func anImageAndAnAliasedLinkInTheSameLineHideTheirTargets() {
        let line = "![alt text](pic.png) [[Page|shown]] pic Page\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "pic", occurrence: 0, offset: 0, in: line) == 36)
        #expect(SourceJump.caret(line: 0, word: "Page", occurrence: 0, offset: 0, in: line) == 40)
    }

    @Test func aCommentIsNotShown() {
        let line = "prefix %% hello %% hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: line) == 19)
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 2, in: line) == 21)
    }

    @Test func underscoresInCodeAreShownAsWritten() {
        let line = "`_hello_` hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: line) == 10)
        // the word of the code is `_hello_`, with its underscores
        #expect(SourceJump.caret(line: 0, word: "_hello_", occurrence: 0, offset: 1, in: line) == 2)
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 1, offset: 0, in: line) == 0)
    }

    /// One line, many kinds of syntax: what is the `occurrence`-th `hello` the preview shows, and where is it.
    @Test(arguments: [
        // comment, code, emphasis, link, wikilink on one line
        ("%% hello %% `hello` _hello_ [hello](hello.md) [[hello|alias]] hello", 0, 13),
        ("%% hello %% `hello` _hello_ [hello](hello.md) [[hello|alias]] hello", 1, 21),
        ("%% hello %% `hello` _hello_ [hello](hello.md) [[hello|alias]] hello", 2, 29),
        ("%% hello %% `hello` _hello_ [hello](hello.md) [[hello|alias]] hello", 3, 62),
        // a wikilink without an alias shows its target, an alias its text; an image shows no text
        ("%% hello %% [[hello]] [[x|hello]] ![hello](hello.png) hello", 0, 14),
        ("%% hello %% [[hello]] [[x|hello]] ![hello](hello.png) hello", 1, 26),
        ("%% hello %% [[hello]] [[x|hello]] ![hello](hello.png) hello", 2, 54),
        // inside code nothing is syntax: a comment, a link and emphasis are shown as written
        ("`%% hello %% [hello](hello.md) *hello*` hello", 0, 4),
        ("`%% hello %% [hello](hello.md) *hello*` hello", 1, 14),
        ("`%% hello %% [hello](hello.md) *hello*` hello", 3, 32),
        ("`%% hello %% [hello](hello.md) *hello*` hello", 4, 40),
        // a list marker, a task box and a quote are not shown, a heading too
        ("- [ ] hello 1 hello", 1, 14),
        ("> hello **hello**", 1, 10),
        ("## hello hello", 1, 9),
        // an emphasis around a part of a word
        ("foo**hello**bar hello", 0, 16),
    ])
    func syntaxCombinations(line: String, occurrence: Int, expected: Int) {
        let text = (line + "\n") as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: occurrence, offset: 0, in: text) == expected)
    }

    @Test(arguments: [
        // an embedded picture, with and without an alias or a size, a note, a diagram, a PDF, one that is not there
        ("![[hello.png]] hello", 15),
        ("![[x.png|hello]] hello", 17),
        ("![[hello.png|300]] hello", 19),
        ("![[hello]] hello", 11),
        ("![[hello.puml]] hello", 16),
        ("![[hello.pdf#page=2]] hello", 22),
        ("![[nothere.png]] hello", 17),
        ("before ![[hello.png]] hello", 22),
    ])
    func anEmbedShowsNoTextOfTheLine(line: String, expected: Int) {
        let text = (line + "\n") as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: text) == expected)
    }

    /// Every kind of link of the tokenizer: the word `hello` in the label, in the name of the reference and after it.
    @Test(arguments: [
        // a reference link: the label is shown, the name of the reference is not
        ("[hello][ref] hello\n\n[ref]: x\n", 0, 0, 1),
        ("[hello][ref] hello\n\n[ref]: x\n", 0, 1, 13),
        ("[ref][hello] hello\n\n[hello]: x\n", 0, 0, 13),
        // a collapsed and a shortcut reference show their label
        ("[hello][] hello\n\n[hello]: x\n", 0, 0, 1),
        ("[hello][] hello\n\n[hello]: x\n", 0, 1, 10),
        ("[hello] hello\n\n[hello]: x\n", 0, 1, 8),
        // a reference picture shows no text
        ("![hello][ref] hello\n\n[ref]: x\n", 0, 0, 14),
        ("![hello] hello\n\n[hello]: x\n", 0, 0, 9),
        // a footnote mark is a number; its definition shows its text, not its name
        ("note[^hello] hello\n\n[^hello]: text hello\n", 0, 0, 13),
        ("note[^hello] hello\n\n[^hello]: text hello\n", 2, 0, 35),
        // the definition of a link is not shown at all
        ("[ref] x\n\n[ref]: http://hello.example \"hello\"\n", 2, 0, 9),
        // a link, a picture, an embed and a wikilink around the same word
        ("[hello](hello.md) hello", 0, 1, 18),
        ("![hello](hello.png) hello", 0, 0, 20),
        ("[[hello|alias]] [[x|hello]] hello", 0, 1, 28),
    ])
    func everyKindOfLinkShowsOnlyItsText(text: String, line: Int, occurrence: Int, expected: Int) {
        let source = text as NSString
        #expect(SourceJump.caret(line: line, word: "hello", occurrence: occurrence, offset: 0, in: source) == expected)
    }

    @Test func everyKindOfLinkHasARole() {
        let roles: [(TokenKind, VisibleLine.Role)] = [
            (.link, .label), (.linkReference, .label), (.wikilink, .aliasable), (.linkText, .text),
            (.linkTarget, .destination), (.linkDefinition, .definition), (.image, .nothing),
            (.imageReference, .nothing), (.embed, .nothing), (.footnoteReference, .nothing), (.url, .text),
        ]
        for (kind, role) in roles { #expect(VisibleLine.role(of: kind) == role, "\(kind)") }
    }

    @Test func theMarkOfAFootnoteIsNotAWordOfTheLine() {
        // the page counts the two `1` of the line and not the number it makes up for the footnote
        let line = "1 [^a] 1\n\n[^a]: x\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "1", occurrence: 1, offset: 0, in: line) == 7)
        #expect(SourceJump.caret(line: 0, word: "1", occurrence: 0, offset: 0, in: line) == 0)
    }

    @Test func aWordAfterACodeSpanOverLinesIsTheSecondOfItsLine() {
        let line = "before `one\ntwo` two\n" as NSString
        #expect(SourceJump.caret(line: 1, word: "two", occurrence: 1, offset: 0, in: line) == 17)
    }

    @Test func anHTMLCommentIsNotShownButOneInCodeIs() {
        let line = "before <!-- hello --> hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 2, in: line) == 24)
        let code = "`<!-- hello -->` hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 1, offset: 0, in: code) == 17)
    }

    @Test func aWordInACellOfATableIsTheNthOfTheRow() {
        let row = "| hello | hello |\n| --- | --- |\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 1, offset: 0, in: row) == 10)
    }

    @Test func anEscapeAndAnEntityAreShownAsWhatTheyStandFor() {
        // the page shows `hello_world` for `hello\_world`: the backslash is not there
        let escaped = "prefix hello\\_world hello_world\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello_world", occurrence: 1, offset: 0, in: escaped) == 20)
        // `&amp;` is `&` (no word), `&#65;` is `A` (a word), `&nbsp;` is a space
        let entities = "a&amp;b &#65; &nbsp;c\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "A", occurrence: 0, offset: 0, in: entities) == 8)
        #expect(SourceJump.caret(line: 0, word: "b", occurrence: 0, offset: 0, in: entities) == 6)
        // an escaped ampersand is not the start of an entity; code is as written
        let literal = "\\&amp; `a\\_b` a\\_b\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "amp", occurrence: 0, offset: 0, in: literal) == 2)
        #expect(SourceJump.caret(line: 0, word: "a", occurrence: 0, offset: 0, in: literal) == 8)
        #expect(SourceJump.caret(line: 0, word: "a_b", occurrence: 0, offset: 0, in: literal) == 14)
    }

    @Test func anEscapedOpenerIsTextAndANoteHoldsBalancedBrackets() {
        // the comment is not one: its words are on the page
        let escaped = "prefix \\<!-- hello --> hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: escaped) == 13)
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 1, offset: 0, in: escaped) == 23)
        // the note is drawn with the footnotes, with the `]` inside it
        let note = "n ^[a [x] hello] hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: note) == 17)
        let escapedBracket = "n ^[a \\] hello] hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: escapedBracket) == 16)
    }

    @Test func aCodeSpanInANoteEndsAtARunOfExactlyItsLength() {
        // the run of three is not the end of the span opened by two: the `]` before it closes the note
        let note = "n ^[a ``x ]``` y] hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "y", occurrence: 0, offset: 0, in: note) == 15)
    }

    @Test func theChipsOfATaskAreNotWordsButTheDatesOfOtherLinesAre() {
        let task = "- [ ] x @2026-12-11 !! hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "hello", occurrence: 0, offset: 0, in: task) == 23)
        #expect(SourceJump.caret(line: 0, word: "2026", occurrence: 0, offset: 0, in: task) == 0)
        let plain = "- x @2026-12-11 hello\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "2026", occurrence: 0, offset: 0, in: plain) == 5)
    }

    @Test func aWordWithAccentsIsFoundWhole() {
        let line = "žluťoučký kůň úpěl\n" as NSString
        #expect(SourceJump.caret(line: 0, word: "kůň", occurrence: 0, offset: 1, in: line) == 11)
        #expect(SourceJump.caret(line: 0, word: "ůň", occurrence: 0, offset: 0, in: line) == 0)
    }

    @Test func theOffsetStaysInsideTheWord() {
        #expect(SourceJump.caret(line: 1, word: "word", occurrence: 0, offset: 99, in: text) == 17)
    }
}

@MainActor
private final class JumpBuffer: EditorBuffer {
    var text = ""
    var revealed: [NSRange] = []
    var carets: [Int] = []
    var scrolls: [Double] = []
    var focused = 0

    func replace(_ range: NSRange, with replacement: String) {}
    func load(_ text: String) { self.text = text }
    func reveal(_ range: NSRange) { revealed.append(range) }
    func placeCaret(at location: Int) { carets.append(location) }
    func scroll(toTopLine line: Double) { scrolls.append(line) }
    func focusEditor() { focused += 1 }
}

@MainActor
@Suite struct SourceJumpSessionTests {
    private let text = "first\nsecond word word\nthird\n"

    private func attached() -> (EditorSession, JumpBuffer) {
        let session = EditorSession(text: text)
        let buffer = JumpBuffer()
        session.attach(buffer)
        return (session, buffer)
    }

    @Test func linesAreSelectedAndTheEditorGetsTheKeyboard() {
        let (session, buffer) = attached()
        session.reveal(lines: 1...2)
        #expect(buffer.revealed == [NSRange(location: 6, length: 23)])
        #expect(buffer.focused == 1)
    }

    @Test func aClickPutsTheCursorIntoTheWord() {
        let (session, buffer) = attached()
        session.place(line: 1, word: "word", occurrence: 1, offset: 2)
        #expect(buffer.carets == [20])
        session.place(line: 2, word: nil)
        #expect(buffer.carets == [20, 23])
    }

    @Test func theTopLineOfThePreviewBecomesTheTopLineOfTheEditor() {
        let (session, buffer) = attached()
        session.place(atTopLine: 1.5)
        #expect(buffer.carets == [6])
        #expect(buffer.scrolls == [1.5])
        session.place(atTopLine: .nan)
        session.place(atTopLine: -1)
        #expect(buffer.carets == [6])
    }

    @Test func aJumpThatWaitsIsDroppedWhenTheNoteChanges() {
        let session = EditorSession(text: text)
        session.place(line: 1, word: nil)
        session.open(text: "other\n")
        let buffer = JumpBuffer()
        session.attach(buffer)
        #expect(buffer.carets.isEmpty)
    }

    @Test func aJumpBeforeTheEditorExistsWaitsForIt() {
        let session = EditorSession(text: text)
        session.place(line: 1, word: "second", occurrence: 0, offset: 0)
        let buffer = JumpBuffer()
        session.attach(buffer)
        #expect(buffer.carets == [6])
        // it is used once
        session.detach()
        let other = JumpBuffer()
        session.attach(other)
        #expect(other.carets.isEmpty)
    }

    // The position the parser of the preview gave (#657): a straight jump, the word only without it.

    @Test func aPositionGoesStraightToTheColumn() {
        let source = "para text\n- item *em*\n> quote\n> [!note] Title\n> body\n| a | b |\n" as NSString
        // paragraph; list (the prefix `- ` counted); quote; callout body; table cell
        #expect(SourceJump.offset(line: 0, column: 5, in: source) == 5)
        #expect(SourceJump.offset(line: 1, column: 3, in: source) == 13)
        #expect(SourceJump.offset(line: 1, column: 8, in: source) == 18)
        #expect(SourceJump.offset(line: 2, column: 2, in: source) == 24)
        #expect(SourceJump.offset(line: 4, column: 2, in: source) == 48)
        #expect(SourceJump.offset(line: 5, column: 6, in: source) == 59)
    }

    @Test func aPositionAfterAnEscapeAndAnEntityIsNotShifted() {
        // the word search drops these; the column counts them as written
        let source = "a \\* b &amp; c\n" as NSString
        #expect(SourceJump.offset(line: 0, column: 5, in: source) == 5)  // at `b`, after the escape
        #expect(SourceJump.offset(line: 0, column: 12, in: source) == 12)  // after `&amp;`
        #expect(source.substring(from: 12).hasPrefix(" c"))
    }

    @Test func aGeneratedElementJumpsToTheStartOfItsToken() {
        // `[[note|]]` shows the name of the note; the page gives the start of the token
        let source = "see [[note]] here\n" as NSString
        #expect(SourceJump.offset(line: 0, column: 4, in: source) == 4)
    }

    @Test func aPositionCountsUTF16Units() {
        let source = "😀 text\n" as NSString
        #expect(SourceJump.offset(line: 0, column: 3, in: source) == 3)
    }

    @Test func theEndOfALineIsAPlaceButNotItsLineBreak() {
        let source = "ab\ncd" as NSString
        #expect(SourceJump.offset(line: 0, column: 2, in: source) == 2)
        #expect(SourceJump.offset(line: 0, column: 3, in: source) == nil)
        #expect(SourceJump.offset(line: 1, column: 2, in: source) == 5)
        #expect(SourceJump.offset(line: 2, column: 0, in: source) == nil)
        #expect(SourceJump.offset(line: -1, column: 0, in: source) == nil)
        #expect(SourceJump.offset(line: 0, column: -1, in: source) == nil)
    }

    @Test func theSessionJumpsToThePositionAndFallsBackToTheWordWithoutIt() {
        let (session, buffer) = attached()
        // `second word word`: line 1 starts at 6; the position wins over the word
        session.place(line: 1, word: "word", occurrence: 0, offset: 0, source: (line: 1, column: 3))
        #expect(buffer.carets == [9])
        // no position: the word
        session.place(line: 1, word: "word", occurrence: 1, offset: 1)
        #expect(buffer.carets == [9, 19])
        // a position the note does not have: the word again
        session.place(line: 1, word: "word", occurrence: 0, offset: 0, source: (line: 1, column: 99))
        #expect(buffer.carets == [9, 19, 13])
        session.place(line: 1, word: nil, source: (line: 9, column: 0))
        #expect(buffer.carets == [9, 19, 13, 6])
    }

    @Test func theCaretLineFollowsTheSelection() {
        let (session, _) = attached()
        #expect(session.caretLine == 0)
        session.selection = NSRange(location: 8, length: 0)
        #expect(session.caretLine == 1)
        session.selection = NSRange(location: 24, length: 3)
        #expect(session.caretLine == 2)
    }
}

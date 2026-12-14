import Foundation
import MarkdownKit
import Testing

@testable import EditorKit

@Suite struct TaskCommandTests {
    @Test(arguments: [
        ("- [ ] a|", "- [x] a done:2026-12-11|"),
        ("- [@] a|", "- [x] a done:2026-12-11|"),
        ("- [x] a done:2026-12-10|", "- [ ] a|"),
        ("- [-] a|", "- [ ] a|"),
        ("- [ ] a @2026-12-12 !! ^id|", "- [x] a @2026-12-12 !! done:2026-12-11 ^id|"),
        ("- [x] a done:2026-12-10 ^id|", "- [ ] a ^id|"),
        ("    - [ ] nested|", "    - [x] nested done:2026-12-11|"),
        ("> - [ ] quoted|", "> - [x] quoted done:2026-12-11|"),
        ("1. [ ] numbered|", "1. [x] numbered done:2026-12-11|"),
        ("1) [ ] numbered|", "1) [x] numbered done:2026-12-11|"),
        ("- [ ] a  |", "- [x] a done:2026-12-11|"),
    ])
    func toggles(input: String, expected: String) {
        #expect(run(.toggleTask, input) == expected)
    }

    @Test(arguments: [
        ("-  [ ] task|", "-  [x] task done:2026-12-11|"),
        ("-\t[ ] task|", "-\t[x] task done:2026-12-11|"),
        ("1.  [ ] task|", "1.  [x] task done:2026-12-11|"),
        ("- [ ]   task|", "- [x]   task done:2026-12-11|"),
        ("    -  [@] nested|", "    -  [x] nested done:2026-12-11|"),
    ])
    func spacesAroundTheCheckboxAsInMarkdownKit(input: String, expected: String) {
        #expect(run(.toggleTask, input) == expected)
    }

    @Test func enterAfterATaskWithMoreSpaces() {
        #expect(run(.newline, "-  [ ] task|") == "-  [ ] task\n- [ ] |")
    }

    @Test func anOldDoneIsReplaced() {
        #expect(run(.toggleTask, "- [@] a done:2026-01-01|") == "- [x] a done:2026-12-11|")
    }

    @Test func aPlainItemBecomesATask() {
        #expect(run(.toggleTask, "- a|") == "- [ ] a|")
        #expect(run(.toggleTask, "- ‸a") == "- [ ] ‸a")
    }

    @Test func otherLinesHaveNoTask() {
        #expect(run(.toggleTask, "text|") == nil)
        #expect(run(.toggleTask, "- [ ] a|", kind: .code) == nil)
    }

    @Test func theCaretStaysOnItsCharacter() {
        #expect(run(.toggleTask, "- [ ] ‸a") == "- [x] ‸a done:2026-12-11")
        #expect(run(.toggleTask, "- [ ] a b‸") == "- [x] a b done:2026-12-11‸")
    }

    @Test func onlyTheFirstDoneTokenIsMetadata() {
        // Reopening removes the first token; a second one is plain text (docs/07).
        #expect(run(.toggleTask, "- [x] task done:2026-12-01 done:2026-12-02|") == "- [ ] task done:2026-12-02|")
    }

    @Test func aDoneInCodeOrALinkIsText() {
        #expect(
            run(.toggleTask, "- [x] show `done:2026-01-01` example done:2026-12-01|")
                == "- [ ] show `done:2026-01-01` example|")
        #expect(run(.toggleTask, "- [x] see [[a done:2026-01-01]] text|") == "- [ ] see [[a done:2026-01-01]] text|")
        #expect(run(.toggleTask, "- [x] has done:2026-13-45 only|") == "- [ ] has done:2026-13-45 only|")
        #expect(run(.toggleTask, "- [x] xdone:2026-01-01 text|") == "- [ ] xdone:2026-01-01 text|")
    }

    @Test func aDoneInCodeIsNotReplacedWhenCompleting() {
        #expect(
            run(.toggleTask, "- [@] show `done:2026-01-01` text|")
                == "- [x] show `done:2026-01-01` text done:2026-12-11|")
    }

    @Test func datesAreGregorian() throws {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = try #require(TimeZone(identifier: "UTC"))
        let moment = Date(timeIntervalSince1970: 1_797_000_000)
        #expect(buddhist.component(.year, from: moment) == 2569)
        #expect(EditorContext.todayText(moment, calendar: .gregorianLocal).hasPrefix("2026-"))
        #expect(Calendar.gregorianLocal.identifier == .gregorian)
    }

    @Test(arguments: [
        (TaskMarkerState.inProgress, "- [ ] a|", "- [@] a|"),
        (.inProgress, "- [@] a|", "- [ ] a|"),
        (.cancelled, "- [ ] a|", "- [-] a|"),
        (.cancelled, "- [-] a|", "- [ ] a|"),
        (.cancelled, "- [x] a done:2026-12-10|", "- [-] a|"),
        (.inProgress, "- [x] a done:2026-12-10|", "- [@] a|"),
        (.postponed, "- [ ] a @2026-12-20|", "- [~] a @2026-12-20|"),
        (.postponed, "- [~] a @2026-12-20|", "- [ ] a @2026-12-20|"),
        (.postponed, "- [x] a done:2026-12-10|", "- [~] a|"),
    ])
    func setsTheState(state: TaskMarkerState, input: String, expected: String) {
        #expect(run(.setTask(state), input) == expected)
    }

    @Test func completingAPostponedRepeatingTaskAddsTheNextOccurrence() throws {
        let result = try #require(run(.setTask(.done), "- [~] a @2026-12-11 every week|"))
        #expect(result.contains("- [ ] a @2026-12-18 every week"))
        #expect(result.contains("- [x] a @2026-12-11 every week"))
    }

    @Test func stateOfALine() {
        #expect(EditorCommands.taskState(in: "- [@] a" as NSString, at: 3) == .inProgress)
        #expect(EditorCommands.taskState(in: "- [X] a" as NSString, at: 0) == .done)
        #expect(EditorCommands.taskState(in: "- [~] a" as NSString, at: 0) == .postponed)
        #expect(EditorCommands.taskState(in: "- a" as NSString, at: 0) == nil)
    }
}

@Suite struct InlineCommandTests {
    @Test(arguments: [
        (InlineStyle.bold, "‹text›", "**‹text›**"),
        (.italic, "‹text›", "*‹text›*"),
        (.strikethrough, "‹text›", "~~‹text›~~"),
        (.highlight, "‹text›", "==‹text›=="),
        (.bold, "a ‹text› b", "a **‹text›** b"),
        (.bold, "**‹text›**", "‹text›"),
        (.bold, "‹**text**›", "‹text›"),
        (.italic, "*‹text›*", "‹text›"),
        (.italic, "**‹text›**", "***‹text›***"),
        (.italic, "‹**text**›", "*‹**text**›*"),
        (.strikethrough, "~~‹text›~~", "‹text›"),
        (.highlight, "==‹text›==", "‹text›"),
    ])
    func wrapsAndUnwraps(style: InlineStyle, input: String, expected: String) {
        #expect(run(.wrap(style), input) == expected)
    }

    @Test func withoutSelectionInsertsThePair() {
        #expect(run(.wrap(.bold), "a ‸ b") == "a **‸** b")
        #expect(run(.wrap(.italic), "‸") == "*‸*")
    }

    @Test(arguments: [
        ("‹text›", "https://example.com", "[text](https://example.com)‸"),
        ("‹text›", nil, "[text](‸)"),
        ("‸", "https://example.com", "[‸]()"),
        ("‸", nil, "[‸]()"),
        ("‹žluťoučký kůň›", nil, "[žluťoučký kůň](‸)"),
    ])
    func link(input: String, clipboard: String?, expected: String) {
        #expect(run(.link, input, clipboard: clipboard) == expected)
    }

    @Test(arguments: [
        (1, "text‸", "# text‸"),
        (2, "text‸", "## text‸"),
        (6, "text‸", "###### text‸"),
        (3, "# text‸", "### text‸"),
        (2, "## text‸", "text‸"),
        (1, "‸", "# ‸"),
        (1, "a\ntext‸\nb", "a\n# text‸\nb"),
        (1, "#hashtag‸", "# #hashtag‸"),
        (1, "   ## x‸", "# x‸"),
    ])
    func heading(level: Int, input: String, expected: String) {
        #expect(run(.heading(level), input) == expected)
    }

    @Test func headingLevelOutOfRange() {
        #expect(run(.heading(0), "a|") == nil)
        #expect(run(.heading(7), "a|") == nil)
    }

    @Test(arguments: [
        ("‹text›", "‹%% text %%›"),
        ("‹%% text %%›", "‹text›"),
        ("a ‹b› c", "a ‹%% b %%› c"),
        ("line‸", "%% line‸ %%"),
        ("%% line %%‸", "line‸"),
        ("a\nline‸\nb", "a\n%% line‸ %%\nb"),
        ("%%‸%%", "‸"),
    ])
    func comment(input: String, expected: String) {
        #expect(run(.toggleComment, input) == expected)
    }
}

@Suite struct PairTests {
    @Test(arguments: [
        ("(", "a ‸", "a (‸)"),
        ("[", "a ‸", "a [‸]"),
        ("`", "a ‸", "a `‸`"),
        ("[", "[‸]", "[[‸]]"),
        ("(", "‸", "(‸)"),
    ])
    func completesBrackets(typed: String, input: String, expected: String) {
        #expect(run(.typed(typed), input) == expected)
    }

    @Test(arguments: [
        ("(", "‹x›", "(‹x›)"),
        ("[", "‹x›", "[‹x›]"),
        ("`", "‹x›", "`‹x›`"),
        ("\"", "‹x›", "\"‹x›\""),
        ("*", "‹x›", "*‹x›*"),
        ("_", "‹x›", "_‹x›_"),
        ("=", "‹x›", "=‹x›="),
        ("*", "a ‹žluťoučký› b", "a *‹žluťoučký›* b"),
    ])
    func wrapsASelection(typed: String, input: String, expected: String) {
        #expect(run(.typed(typed), input) == expected)
    }

    @Test(arguments: [
        ("\"", "a ‸"),
        ("*", "a ‸"),
        ("_", "a ‸"),
        ("=", "a ‸"),
        ("(", "‸word"),
        ("[", "‸word"),
        ("a", "‸"),
        ("{", "‹x›"),
    ])
    func leavesTheCharacterAlone(typed: String, input: String) {
        #expect(run(.typed(typed), input) == nil)
    }

    @Test(arguments: [
        (")", "(a‸)", "(a)‸"),
        ("]", "[a‸]", "[a]‸"),
        ("`", "`a‸`", "`a`‸"),
    ])
    func typingTheClosingCharacterJumpsOverIt(typed: String, input: String, expected: String) {
        #expect(run(.typed(typed), input) == expected)
    }

    @Test(arguments: [
        (")", "a‸)"),
        ("]", "a‸]"),
    ])
    func aClosingCharacterWithoutAnOpenOneIsInserted(typed: String, input: String) {
        #expect(run(.typed(typed), input) == nil)
    }

    @Test func typingAFenceGivesThreeBackticks() {
        var state = "‸"
        for expected in ["`‸`", "``‸", "```‸"] {
            let result = run(.typed("`"), state)
            // The third backtick is typed by the platform itself (nil): the text is then "```".
            if let result {
                state = result
                #expect(result == expected)
            } else {
                #expect(expected == "```‸")
            }
        }
    }

    @Test func noPairsInCodeAndFrontmatter() {
        #expect(run(.typed("("), "a ‸", kind: .code) == nil)
        #expect(run(.typed("("), "a ‸", kind: .frontmatter) == nil)
    }

    @Test(arguments: [
        ("(‸)", "‸"),
        ("[‸]", "‸"),
        ("`‸`", "‸"),
        ("a [[‸]]", "a [‸]"),
    ])
    func backspaceRemovesAnEmptyPair(input: String, expected: String) {
        #expect(run(.deleteBackward, input) == expected)
    }

    @Test(arguments: ["(a‸)", "(‸", "‸)", "a‸", "‹(›)"])
    func backspaceElsewhereIsLeftAlone(input: String) {
        #expect(run(.deleteBackward, input) == nil)
    }
}

@Suite struct KeyMapTests {
    @Test(arguments: [
        (KeyChord("return"), EditorCommand.newline),
        (KeyChord("tab"), .indent),
        (KeyChord("tab", .shift), .outdent),
        (KeyChord("up", .option), .moveUp),
        (KeyChord("down", .option), .moveDown),
        (KeyChord("return", .command), .toggleTask),
        (KeyChord(".", [.command, .shift]), .setTask(.inProgress)),
        (KeyChord("-", [.command, .shift]), .setTask(.cancelled)),
        (KeyChord(",", [.command, .shift]), .setTask(.postponed)),
        (KeyChord("b", .command), .wrap(.bold)),
        (KeyChord("B", .command), .wrap(.bold)),
        (KeyChord("i", .command), .wrap(.italic)),
        (KeyChord("x", [.command, .shift]), .wrap(.strikethrough)),
        (KeyChord("h", [.command, .shift]), .wrap(.highlight)),
        (KeyChord("k", [.command, .shift]), .link),
        (KeyChord("1", .command), .heading(1)),
        (KeyChord("6", .command), .heading(6)),
        (KeyChord("/", .command), .toggleComment),
    ])
    func shortcuts(chord: KeyChord, command: EditorCommand) {
        #expect(EditorKeyMap.command(for: chord) == command)
    }

    @Test func commandKIsLeftToTheApp() {
        // ⌘K is the search of the vault (docs/09); the link is ⇧⌘K.
        #expect(EditorKeyMap.command(for: KeyChord("k", .command)) == nil)
    }

    @Test func unknownShortcutsAreNotUsed() {
        #expect(EditorKeyMap.command(for: KeyChord("b")) == nil)
        #expect(EditorKeyMap.command(for: KeyChord("7", .command)) == nil)
        #expect(EditorKeyMap.command(for: KeyChord("b", [.command, .control])) == nil)
    }

    @Test func everyShortcutIsUnique() {
        let chords = EditorKeyMap.bindings.map(\.chord)
        #expect(Set(chords).count == chords.count)
    }

    @Test func pairCharacters() {
        for character in ["(", "[", "`", "\"", "*", "_", "=", ")", "]"] {
            #expect(EditorCommands.isPairCharacter(character))
        }
        #expect(!EditorCommands.isPairCharacter("a"))
    }
}

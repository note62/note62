import Foundation
import MarkdownKit
import Testing

@testable import EditorKit

@Suite struct AccessoryBarTests {
    @Test func everyActionIsOnAPageOrTrailing() {
        let onPages = AccessoryAction.pages.flatMap { $0 }
        #expect(Set(onPages).union([.dismissKeyboard]) == Set(AccessoryAction.allCases))
        #expect(onPages.count == Set(onPages).count)
    }

    @Test func sourceTextGetsNoMarkdownButtons() {
        #expect(AccessoryAction.pages(isPlainText: false) == AccessoryAction.pages)
        #expect(AccessoryAction.pages(isPlainText: true) == [[.indent, .undo, .redo]])
    }

    @Test func editsUseTheCommandsOfTheShortcuts() {
        #expect(AccessoryAction.bold.command == EditorKeyMap.command(for: KeyChord("b", .command)))
        #expect(AccessoryAction.italic.command == EditorKeyMap.command(for: KeyChord("i", .command)))
        #expect(AccessoryAction.link.command == EditorKeyMap.command(for: KeyChord("k", [.command, .shift])))
        #expect(AccessoryAction.indent.command == EditorKeyMap.command(for: KeyChord("tab")))
        #expect(AccessoryAction.outdent.command == EditorKeyMap.command(for: KeyChord("tab", .shift)))
    }

    @Test func platformActionsMakeNoEdit() {
        #expect(AccessoryAction.undo.command == nil)
        #expect(AccessoryAction.redo.command == nil)
        #expect(AccessoryAction.dismissKeyboard.command == nil)
    }

    @Test func everyActionHasATitleOrASymbol() {
        for action in AccessoryAction.allCases { #expect(action.title != nil || action.symbol != nil) }
    }

    // The parser of `.strings` files of Foundation is the one of Apple platforms.
    #if canImport(Darwin)
    @Test func everyActionHasALabelInEveryLanguage() throws {
        for language in Bundle.module.localizations {
            let path = try #require(
                Bundle.module.path(
                    forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language))
            let table = try #require(NSDictionary(contentsOfFile: path) as? [String: String])
            for action in AccessoryAction.allCases {
                #expect(table[action.labelKey]?.isEmpty == false, "\(language) \(action.labelKey)")
            }
        }
    }
    #endif
}

/// The inputs use `‸` for the caret and `‹…›` for the selection (see `Marked`).
@Suite struct InsertCommandTests {
    @Test(arguments: [
        ("‸", "#‸"),
        ("text ‸", "text #‸"),
        ("text‸", "text #‸"),
        ("(‸)", "( #‸)"),
        ("a\n‸", "a\n#‸"),
        ("a ‹b›", "a #‸b"),
        ("a‹b›", "a #‸b"),
        ("#‸", "##‸"),
        ("##‸", "###‸"),
        ("> #‸", "> ##‸"),
        ("  #‸", "  ##‸"),
        ("a#‸", "a# #‸"),
        ("**‸", "** #‸"),
        ("_‸", "_ #‸"),
        ("~~‸", "~~ #‸"),
        ("==‸", "== #‸"),
        ("`‸", "` #‸"),
    ])
    func insertsATag(input: String, expected: String) {
        #expect(run(.insertTag, input) == expected)
    }

    @Test(arguments: [("‸", "@‸"), ("do it‸", "do it @‸"), ("do ‹it›", "do @‸it")])
    func insertsADate(input: String, expected: String) {
        #expect(run(.insertDate, input) == expected)
    }

    /// What the parser reads after the button and some typing (a space ends the word): a tag or a date wherever the
    /// button puts it. Not in code (`` `‸` ``), where nothing is read.
    @Test(arguments: [
        "‸", "text ‸", "text‸", "(‸)", "\"‸\"", "**‸**", "_‸_", "~~‸~~", "==‸==", "a\n‸", "> ‸", "#‸",
    ])
    func theInsertedTriggerIsReadByTheParser(marked: String) throws {
        let caret = Marked(marked)
        for (command, typed, isRead) in [
            (EditorCommand.insertTag, "project", { (kind: TokenKind) in kind == .tag }),
            (.insertDate, "2026-12-11", { (kind: TokenKind) in kind == .date }),
        ] {
            let edit = try #require(
                EditorCommands.edit(command, in: caret.text as NSString, selection: caret.selection))
            var text = edit.applying(to: caret.text)
            let offset = edit.selection.location
            text = (text as NSString).replacingCharacters(in: NSRange(location: offset, length: 0), with: typed + " ")
            let tokens = MarkdownTokenizer(text).tokens
            // The heading `#` is no tag: `##` and a space in front make the other kinds of the line.
            if marked == "#‸", command == .insertTag { continue }
            #expect(
                tokens.contains { isRead($0.kind) },
                "\(command) in \(marked.debugDescription): \(text.debugDescription)")
        }
    }

    @Test func aDateAfterAHashGetsASpace() {
        #expect(run(.insertDate, "#‸") == "# @‸")
    }

    @Test func theBoundaryIsTheOneOfTheParser() {
        #expect(TriggerBoundary.allows(after: 0x20))
        #expect(TriggerBoundary.allows(after: 0x09))
        #expect(!TriggerBoundary.allows(after: 0x28))
        #expect(!TriggerBoundary.allows(after: 0xD800))
    }

    @Test func triggersAreNotInsertedInCode() {
        #expect(run(.insertTag, "‸", kind: .code) == nil)
        #expect(run(.insertDate, "‸", kind: .frontmatter) == nil)
        #expect(run(.insertWikiLink, "‸", kind: .code) == nil)
    }

    @Test(arguments: [
        ("‸", "[[‸]]"),
        ("see ‸", "see [[‸]]"),
        ("see ‹note›", "see [[note]]‸"),
        ("‹a b›\nc", "[[a b]]‸\nc"),
    ])
    func insertsAWikiLink(input: String, expected: String) {
        #expect(run(.insertWikiLink, input) == expected)
    }

    @Test func aLinkDoesNotWrapSeveralLines() {
        #expect(run(.insertWikiLink, "‹a\nb›") == nil)
        #expect(run(.insertEmbed, "‹a\nb›") == nil)
    }

    @Test(arguments: [("‸", "![[‸]]"), ("‹pic.png›", "![[pic.png]]‸")])
    func insertsAnEmbed(input: String, expected: String) {
        #expect(run(.insertEmbed, input) == expected)
    }

    @Test(arguments: [
        ("‸", "- [ ] ‸"),
        ("text‸", "- [ ] text‸"),
        ("te‸xt", "- [ ] te‸xt"),
        ("  indented‸", "  - [ ] indented‸"),
        ("> quoted‸", "> - [ ] quoted‸"),
        ("- item‸", "- [ ] item‸"),
        ("1. item‸", "1. [ ] item‸"),
        ("  - item‸", "  - [ ] item‸"),
        ("‹one\ntwo›", "- [ ] ‹one\n- [ ] two›"),
        ("‹- [x] done\nplain›", "‹- [x] done\n- [ ] plain›"),
        ("‹one\n\ntwo›", "- [ ] ‹one\n\n- [ ] two›"),
        ("‹one\n  \n>\ntwo›", "- [ ] ‹one\n  \n>\n- [ ] two›"),
    ])
    func makesTasks(input: String, expected: String) {
        #expect(run(.insertTask, input) == expected)
    }

    @Test func aBlankLineWithTheCaretBecomesATask() {
        #expect(run(.insertTask, "a\n‸\nb") == "a\n- [ ] ‸\nb")
        #expect(run(.insertTask, "‹\n›") == nil)
    }

    @Test func aTaskStaysATask() {
        #expect(run(.insertTask, "- [ ] a‸") == nil)
        #expect(run(.insertTask, "- [x] a‸") == nil)
        #expect(run(.insertTask, "‸", kind: .code) == nil)
    }

    @Test(arguments: [
        ("‸", "```\n‸\n```"),
        ("text‸", "text\n```\n‸\n```"),
        ("‸text", "```\n‸\n```\ntext"),
        ("ab‸cd", "ab\n```\n‸\n```\ncd"),
        ("first\n‸", "first\n```\n‸\n```"),
        ("‹code›", "```\n‹code›\n```"),
        ("a ‹b›\nc", "```\n‹a b›\n```\nc"),
        ("‹one\ntwo›", "```\n‹one\ntwo›\n```"),
        ("> text‸", "> text\n> ```\n> ‸\n> ```"),
        ("> ‸", "> ```\n> ‸\n> ```"),
        ("  indented‸", "  indented\n  ```\n  ‸\n  ```"),
        ("‹> a\n> b›", "> ```\n‹> a\n> b›\n> ```"),
        ("‹  code›", "  ```\n‹  code›\n  ```"),
    ])
    func insertsACodeBlock(input: String, expected: String) {
        #expect(run(.insertCodeBlock, input) == expected)
    }

    @Test func theFenceIsLongerThanTheFencesInside() {
        #expect(run(.insertCodeBlock, "‹```swift\nlet a\n```›") == "````\n‹```swift\nlet a\n```›\n````")
        #expect(run(.insertCodeBlock, "‹`````\nx›") == "``````\n‹`````\nx›\n``````")
        #expect(run(.insertCodeBlock, "‹a ``` b›") == "```\n‹a ``` b›\n```")
    }

    @Test func theFenceKnowsInnerFencesWithWindowsLineEnds() {
        #expect(
            run(.insertCodeBlock, "‹example\r\n```\r\npayload\r\n```›")
                == "````\r\n‹example\r\n```\r\npayload\r\n```›\r\n````")
    }

    private struct FenceCount {
        var text: String
        var fences: Int
        var codeLines: Int
    }

    /// The text after the command, with the tokens of `MarkdownKit` saying how many fences it holds.
    private func fences(of command: EditorCommand, _ marked: String) -> FenceCount? {
        guard let result = run(command, marked) else { return nil }
        let text = result.replacingOccurrences(of: "‸", with: "").replacingOccurrences(of: "‹", with: "")
            .replacingOccurrences(of: "›", with: "")
        let tokens = MarkdownTokenizer(text).tokens
        return FenceCount(
            text: text, fences: tokens.filter { $0.kind == .codeFence }.count,
            codeLines: tokens.filter { $0.kind == .codeBlock }.count)
    }

    @Test func aSelectionLeavingTheQuoteIsFencedOutsideIt() throws {
        let result = try #require(fences(of: .insertCodeBlock, "‹> a\nb›"))
        #expect(result.text == "```\n> a\nb\n```")
        // One closed block that holds all four lines.
        #expect(result.fences == 2)
        #expect(result.codeLines == 4)
    }

    @Test func aSelectionInOneQuoteIsFencedInsideIt() throws {
        let result = try #require(fences(of: .insertCodeBlock, "‹> a\n> b›"))
        #expect(result.text == "> ```\n> a\n> b\n> ```")
        #expect(result.fences == 2)
        #expect(result.codeLines == 4)
    }

    @Test func aSelectionSharesOnlyTheCommonPrefix() throws {
        let result = try #require(fences(of: .insertCodeBlock, "‹> a\n> > b›"))
        #expect(result.text == "> ```\n> a\n> > b\n> ```")
        #expect(result.fences == 2)
        #expect(result.codeLines == 4)
    }

    @Test(arguments: ["note\n", "note\r\n", "a\nb", "a\r\nb"])
    func aLinkNeverWrapsALineBreak(selected: String) {
        let text = selected + "next"
        let selection = NSRange(location: 0, length: (selected as NSString).length)
        for command in [EditorCommand.insertWikiLink, .insertEmbed] {
            #expect(EditorCommands.edit(command, in: text as NSString, selection: selection) == nil)
        }
    }

    @Test func aCodeBlockUsesTheLineEndsOfTheText() {
        #expect(run(.insertCodeBlock, "a\r\nb‸") == "a\r\nb\r\n```\r\n‸\r\n```")
    }

    @Test func noCodeBlockInsideCode() {
        #expect(run(.insertCodeBlock, "‸", kind: .code) == nil)
    }

    @Test(arguments: [
        ("- a‸", "    - a‸"),
        ("- a\n- b‸", "- a\n    - b‸"),
        ("‹- a\n- b›", "    ‹- a\n    - b›"),
    ])
    func indentsFromTheBar(input: String, expected: String) {
        #expect(AccessoryAction.indent.command.flatMap { run($0, input) } == expected)
    }

    @Test(arguments: [("    - a‸", "- a‸"), ("‹    - a\n    - b›", "‹- a\n- b›")])
    func outdentsFromTheBar(input: String, expected: String) {
        #expect(AccessoryAction.outdent.command.flatMap { run($0, input) } == expected)
    }

    @Test(arguments: [
        ("‸", "****"),
        ("‹a›", "**a**"),
    ])
    func wrapsFromTheBar(input: String, expected: String) {
        let bold = AccessoryAction.bold.command.flatMap { run($0, input) }
        #expect(
            bold?.replacingOccurrences(of: "‸", with: "").replacingOccurrences(of: "‹", with: "").replacingOccurrences(
                of: "›", with: "") == expected)
    }

    @Test func linksFromTheBar() {
        #expect(AccessoryAction.link.command.flatMap { run($0, "‹site›") } == "[site](‸)")
        #expect(AccessoryAction.link.command.flatMap { run($0, "‸") } == "[‸]()")
    }

    @Test func italicWithoutASelectionFromTheBar() {
        let result = AccessoryAction.italic.command.flatMap { run($0, "‸") }
        #expect(result == "*‸*")
    }

    @Test func buttonsThatDoNothingInPlaceTypeTheirText() {
        #expect(AccessoryAction.tag.fallbackText == "#")
        #expect(AccessoryAction.date.fallbackText == "@")
        #expect(AccessoryAction.wikiLink.fallbackText == "[[")
        #expect(AccessoryAction.image.fallbackText == "![[")
        #expect(AccessoryAction.indent.fallbackText == "\t")
        #expect(AccessoryAction.task.fallbackText == nil)
        #expect(AccessoryAction.outdent.fallbackText == nil)
        #expect(AccessoryAction.codeBlock.fallbackText == nil)
    }

    @Test func italicFromTheBar() {
        #expect(AccessoryAction.italic.command.flatMap { run($0, "‹a›") } == "*‹a›*")
    }
}

@Suite struct ShortcutTitleTests {
    @Test func theFormattingShortcutsAreListedAndReturnAndTabAreNot() {
        for (chord, command) in EditorKeyMap.bindings {
            let key = EditorKeyMap.discoverabilityKey(for: command)
            let isMenuItem = chord.modifiers.contains(.command) || chord.modifiers.contains(.option)
            #expect((key != nil) == isMenuItem, "\(chord)")
        }
    }

    #if canImport(Darwin)
    @Test func everyTitleExistsInEveryLanguage() throws {
        for language in Bundle.module.localizations {
            let path = try #require(
                Bundle.module.path(
                    forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language))
            let table = try #require(NSDictionary(contentsOfFile: path) as? [String: String])
            for (_, command) in EditorKeyMap.bindings {
                guard let key = EditorKeyMap.discoverabilityKey(for: command) else { continue }
                #expect(table[key]?.isEmpty == false, "\(language) \(key)")
            }
        }
    }
    #endif
}

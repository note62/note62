import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// A text view stand-in that tells the session about an edit of the user, like the real one does.
@MainActor
private final class UserEditBuffer: EditorBuffer {
    var text = ""
    weak var session: EditorSession?

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) { self.text = text }

    func applyUserEdit(_ edit: TextEdit) {
        replace(edit.range, with: edit.replacement)
        session?.userDidEdit()
    }
}

@Suite struct FrontmatterPropertiesTests {
    private let note = """
        ---
        title: Plan
        count: 3
        due: 2026-12-10
        done: false
        tags:
          - garden
          - bike
        link: "[[Other note]]"
        ---
        # Plan

        Text
        """

    private func properties(_ text: String) -> [Property] { FrontmatterEditing.state(of: text).properties }

    @Test func readsTypedValues() {
        let found = properties(note)
        #expect(found.map(\.key) == ["title", "count", "due", "done", "tags", "link"])
        #expect(found[0].value == .text("Plan"))
        #expect(found[1].value == .number("3"))
        #expect(found[2].value == .date("2026-12-10"))
        #expect(found[3].value == .bool(false))
        #expect(found[4].value == .tags(["garden", "bike"]))
        #expect(found[5].value == .link("[[Other note]]"))
    }

    @Test func aNoteWithoutFrontmatterHasNoProperties() {
        #expect(FrontmatterEditing.state(of: "# Title\n") == .none)
    }

    @Test func invalidYAMLIsReportedAndNotEdited() {
        let broken = "---\ntitle: [unclosed\n---\nBody\n"
        guard case .invalid = FrontmatterEditing.state(of: broken) else {
            Issue.record("expected an invalid frontmatter")
            return
        }
        #expect(FrontmatterEditing.setting(.text("x"), for: "a", in: broken) == nil)
        #expect(FrontmatterEditing.removing("title", from: broken) == nil)
    }

    @Test func changingAPropertyKeepsTheOtherLines() throws {
        let updated = try #require(FrontmatterEditing.setting(.number("5"), for: "count", in: note))
        #expect(updated.contains("count: 5\n"))
        #expect(updated.contains("title: Plan\n"))
        #expect(updated.hasSuffix("# Plan\n\nText"))
        #expect(properties(updated).map(\.key) == ["title", "count", "due", "done", "tags", "link"])
    }

    @Test func aBlockListIsReplacedWholeByAFlowList() throws {
        let updated = try #require(FrontmatterEditing.setting(.tags(["garden", "bike", "new"]), for: "tags", in: note))
        #expect(updated.contains("tags: [garden, bike, new]\n"))
        #expect(!updated.contains("  - garden"))
        #expect(properties(updated).first { $0.key == "link" }?.value == .link("[[Other note]]"))
        #expect(properties(updated).first { $0.key == "tags" }?.value == .tags(["garden", "bike", "new"]))
    }

    @Test func aNewPropertyGoesToTheEnd() throws {
        let updated = try #require(FrontmatterEditing.setting(.bool(true), for: "pinned", in: note))
        #expect(properties(updated).last == Property(key: "pinned", value: .bool(true)))
        #expect(updated.contains("pinned: true\n---\n# Plan"))
    }

    @Test func aNoteWithoutFrontmatterGetsOne() throws {
        let updated = try #require(FrontmatterEditing.setting(.text("Hello"), for: "title", in: "# Body\n"))
        #expect(updated == "---\ntitle: Hello\n---\n# Body\n")
        let empty = try #require(FrontmatterEditing.setting(.date("2026-12-10"), for: "due", in: ""))
        #expect(properties(empty) == [Property(key: "due", value: .date("2026-12-10"))])
    }

    @Test func removingAPropertyRemovesItsLines() throws {
        let updated = try #require(FrontmatterEditing.removing("tags", from: note))
        #expect(properties(updated).map(\.key) == ["title", "count", "due", "done", "link"])
        #expect(!updated.contains("garden"))
    }

    @Test func removingTheLastPropertyRemovesTheFrontmatter() throws {
        let updated = try #require(FrontmatterEditing.removing("title", from: "---\ntitle: A\n---\nBody\n"))
        #expect(updated == "Body\n")
    }

    @Test func textThatLooksLikeAnotherTypeIsQuoted() throws {
        for tricky in [
            "true", "42", "2026-12-10", "a: b", "# x", "[x]", " pad ", "", "null", "line\nbreak", "say \"hi\"",
        ] {
            let updated = try #require(FrontmatterEditing.setting(.text(tricky), for: "k", in: "---\na: 1\n---\n"))
            #expect(properties(updated).last?.value == .text(tricky), "\(tricky.debugDescription)")
        }
    }

    @Test func listItemsWithCommasSurviveAFlowList() throws {
        let items = ["a, b", "c]", "plain"]
        let updated = try #require(FrontmatterEditing.setting(.list(items), for: "k", in: "---\na: 1\n---\n"))
        #expect(properties(updated).last?.value == .list(items))
    }

    @Test func anAnchorOthersReferToIsNotDroppedByAnEdit() {
        let text = "---\ntitle: &t A\ncopy: *t\n---\nBody\n"
        #expect(FrontmatterEditing.setting(.text("B"), for: "title", in: text) == nil)
        #expect(FrontmatterEditing.removing("title", from: text) == nil)
        // The alias itself can be replaced: nothing refers to it.
        #expect(
            FrontmatterEditing.setting(.text("C"), for: "copy", in: text) == "---\ntitle: &t A\ncopy: C\n---\nBody\n")
    }

    @Test func timestampsAreValidatedBeforeTheyAreWritten() throws {
        #expect(FrontmatterEditing.isTimestamp("2026-12-10T09:30:00Z"))
        #expect(FrontmatterEditing.isTimestamp("2026-12-10 09:30:00"))
        #expect(!FrontmatterEditing.isTimestamp("2026-02-30"))
        #expect(FrontmatterEditing.isTimestamp("2024-02-29"))
        for bad in ["[", "hello", "a: b", "", "2026-12-10T09:30:00Z # x", "42"] {
            #expect(!FrontmatterEditing.isTimestamp(bad), "\(bad.debugDescription)")
            #expect(
                FrontmatterEditing.setting(.dateTime(bad), for: "at", in: "---\nat: 2026-12-10T09:30:00Z\n---\n")
                    == nil,
                "\(bad.debugDescription)")
        }
        let updated = try #require(
            FrontmatterEditing.setting(
                .dateTime("2026-12-11T10:00:00Z"), for: "at", in: "---\nat: 2026-12-10T09:30:00Z\n---\n"))
        #expect(properties(updated).first?.value == .dateTime("2026-12-11T10:00:00Z"))
    }

    @Test func listsOfNonStringScalarsAreNotEditedAsText() throws {
        let text = "---\nscores: [2, 10]\nflags: [true, no]\nnames: [a, b]\n---\n"
        let found = properties(text)
        #expect(!found[0].value.isEditable)
        #expect(!found[1].value.isEditable)
        #expect(found[2].value == .list(["a", "b"]))
        // Editing another key leaves the numbers as numbers.
        let updated = try #require(FrontmatterEditing.setting(.list(["a"]), for: "names", in: text))
        #expect(updated == "---\nscores: [2, 10]\nflags: [true, no]\nnames: [a]\n---\n")
    }

    @Test func stringsThatYAMLReadsAsOtherTypesAreQuoted() throws {
        let tricky = ["0b101", ".inf", "-.INF", ".nan", "1:20", "1_000", "+12", "0o17", "1e3", "~", "2026-12-10 09:30"]
        for text in tricky {
            let updated = try #require(FrontmatterEditing.setting(.text(text), for: "k", in: "---\na: 1\n---\n"))
            #expect(properties(updated).last?.value == .text(text), "\(text)")
            let list = try #require(FrontmatterEditing.setting(.list([text]), for: "k", in: "---\na: 1\n---\n"))
            #expect(properties(list).last?.value == .list([text]), "\(text)")
            // Tag names are split at spaces, so only the names without one are compared.
            if text.contains(" ") { continue }
            let tags = try #require(
                FrontmatterEditing.setting(.tags(["x" + text]), for: "tags", in: "---\na: 1\n---\n"))
            #expect(properties(tags).last?.value == .tags(["x" + text]), "\(text)")
        }
    }

    @Test func aNumberIsOnlyWrittenPlainWhenYAMLReadsItAsANumber() throws {
        #expect(
            FrontmatterEditing.isNumber("3") && FrontmatterEditing.isNumber("2.5") && FrontmatterEditing.isNumber("-1"))
        #expect(
            !FrontmatterEditing.isNumber("inf") && !FrontmatterEditing.isNumber("abc")
                && !FrontmatterEditing.isNumber(""))
        for bad in ["1 # c", "&a 3", "!!int 3", "*a", "3 "] {
            #expect(!FrontmatterEditing.isNumber(bad), "\(bad.debugDescription)")
            let written = try #require(FrontmatterEditing.setting(.number(bad), for: "k", in: "---\na: 1\n---\n"))
            #expect(!written.contains("k: \(bad)"), "\(bad.debugDescription)")
            #expect(properties(written).last?.value == .text(bad), "\(bad.debugDescription)")
        }
        let updated = try #require(FrontmatterEditing.setting(.number("0b101"), for: "k", in: "---\na: 1\n---\n"))
        #expect(properties(updated).last?.value == .number("5"))
    }

    @Test func lineBreaksAndControlCharactersSurviveWriting() throws {
        let tricky = ["a\u{2028}b", "a\u{2029}b", "a\u{85}b", "a\u{1}b", "a\r\nb", "a\u{7F}b"]
        for text in tricky {
            let plain = try #require(FrontmatterEditing.setting(.text(text), for: "k", in: "---\na: 1\n---\n"))
            #expect(properties(plain).last?.value == .text(text), "\(text.debugDescription)")
            let link = try #require(FrontmatterEditing.setting(.link(text), for: "k", in: "---\na: 1\n---\n"))
            #expect(properties(link).last?.value == .text(text), "\(text.debugDescription)")
        }
    }

    @Test func crlfTextKeepsItsLineEndings() throws {
        let text = "---\r\ntitle: A\r\n---\r\nBody\r\n"
        let updated = try #require(FrontmatterEditing.setting(.text("B"), for: "title", in: text))
        #expect(updated == "---\r\ntitle: B\r\n---\r\nBody\r\n")
        let added = try #require(FrontmatterEditing.setting(.bool(true), for: "x", in: text))
        #expect(added == "---\r\ntitle: A\r\nx: true\r\n---\r\nBody\r\n")
    }

    @Test func aCommentBetweenPropertiesSurvivesAChange() throws {
        let text = "---\ntitle: A\n# note about count\n\ncount: 3 # trailing\n# last\n---\nBody\n"
        let changed = try #require(FrontmatterEditing.setting(.text("B"), for: "title", in: text))
        #expect(changed == "---\ntitle: B\n# note about count\n\ncount: 3 # trailing\n# last\n---\nBody\n")
        let count = try #require(FrontmatterEditing.setting(.number("4"), for: "count", in: text))
        #expect(count.contains("# note about count\n"))
        #expect(count.contains("# last\n"))
        let removed = try #require(FrontmatterEditing.removing("title", from: text))
        #expect(removed == "---\n# note about count\n\ncount: 3 # trailing\n# last\n---\nBody\n")
    }

    @Test func aTrailingCommentOfAnotherLineStays() throws {
        let text = "---\ntitle: A # why\ncount: 3\n---\n"
        let updated = try #require(FrontmatterEditing.setting(.number("4"), for: "count", in: text))
        #expect(updated == "---\ntitle: A # why\ncount: 4\n---\n")
    }

    @Test func aFlowMappingIsNotEdited() {
        let text = "---\n{title: A, count: 3}\n---\nBody\n"
        #expect(FrontmatterEditing.setting(.number("4"), for: "count", in: text) == nil)
        #expect(FrontmatterEditing.setting(.number("4"), for: "new", in: text) == nil)
        #expect(FrontmatterEditing.removing("count", from: text) == nil)
        let multiline = "---\n{title: A,\n count: 3}\n---\n"
        #expect(FrontmatterEditing.setting(.number("4"), for: "count", in: multiline) == nil)
    }

    @Test func aFlowMappingIsShownReadOnly() {
        let state = FrontmatterEditing.state(of: "---\n{title: A, count: 3}\n---\nBody\n")
        #expect(state.isReadOnly)
        #expect(state.properties.map(\.key) == ["title", "count"])
        #expect(!FrontmatterEditing.state(of: note).isReadOnly)
    }

    @Test func nanDoesNotBlockEditingTheOtherProperties() throws {
        let text = "---\nx: .nan\ntitle: A\n---\n"
        let updated = try #require(FrontmatterEditing.setting(.text("B"), for: "title", in: text))
        #expect(updated == "---\nx: .nan\ntitle: B\n---\n")
        #expect(FrontmatterEditing.removing("title", from: text) == "---\nx: .nan\n---\n")
    }

    @Test(arguments: ["!!str |", "&a |", "!!str &a >-"])
    func aBlockScalarAfterATagOrAnchorIsReplacedWhole(header: String) throws {
        let text = "---\nbody: \(header)\n  first\n  # still text\ntags: [x]\n---\n"
        let updated = try #require(FrontmatterEditing.setting(.text("short"), for: "body", in: text))
        #expect(updated == "---\nbody: short\ntags: [x]\n---\n")
    }

    @Test func aChangeThatBreaksAnAliasIsRefused() {
        let text = "---\na: &x 1\nb: *x\n---\n"
        #expect(FrontmatterEditing.setting(.number("2"), for: "a", in: text) == nil)
    }

    @Test func aCommentAtTheEndOfThePropertyLineSurvivesAnEditOfItsValue() throws {
        let text = "---\na: 1  # keep me\nb: \"x # y\" # and me\nc: it's # third\nd: 4\n---\n"
        let first = try #require(FrontmatterEditing.setting(.number("2"), for: "a", in: text))
        #expect(first.contains("a: 2  # keep me\n"))
        let second = try #require(FrontmatterEditing.setting(.text("new"), for: "b", in: text))
        #expect(second.contains("b: new # and me\n"))
        let third = try #require(FrontmatterEditing.setting(.text("z"), for: "c", in: text))
        #expect(third.contains("c: z # third\n"))
        let plain = try #require(FrontmatterEditing.setting(.text("x"), for: "d", in: text))
        #expect(plain.contains("d: x\n"))
    }

    @Test func aHashInsideAValueIsNotACommentAndCRLFIsKept() throws {
        let text = "---\r\na: \"x # y\"\r\nb: v#w\r\nc: 1 # n\r\n---\r\n"
        let first = try #require(FrontmatterEditing.setting(.number("5"), for: "a", in: text))
        #expect(first.contains("a: 5\r\n"))
        let second = try #require(FrontmatterEditing.setting(.number("5"), for: "b", in: text))
        #expect(second.contains("b: 5\r\n"))
        let third = try #require(FrontmatterEditing.setting(.number("6"), for: "c", in: text))
        #expect(third.contains("c: 6 # n\r\n"))
    }

    @Test func aCommentAfterTheKeyOfABlockValueSurvives() throws {
        let text = "---\ntags: # the tags\n  - a\n  - b\nz: 1\n---\n"
        let edited = try #require(FrontmatterEditing.setting(.tags(["q"]), for: "tags", in: text))
        #expect(edited == "---\ntags: [q] # the tags\nz: 1\n---\n")
    }

    @Test func aDoubledApostropheDoesNotEndASingleQuotedValue() throws {
        let text = "---\na: 'it''s # still value'\nb: 'x' # real\n---\n"
        let first = try #require(FrontmatterEditing.setting(.text("new"), for: "a", in: text))
        #expect(first == "---\na: new\nb: 'x' # real\n---\n")
        let second = try #require(FrontmatterEditing.setting(.text("yeah"), for: "b", in: text))
        #expect(second.contains("b: yeah # real\n"))
    }

    @Test func aTabBeforeQuotesAndEscapedQuotesAreRespected() throws {
        let tabbed = "---\na:\t\"x # y\" # note\nb: 1\n---\n"
        let first = try #require(FrontmatterEditing.setting(.text("new"), for: "a", in: tabbed))
        #expect(first == "---\na: new # note\nb: 1\n---\n")
        let escaped = "---\na: \"say \\\"hi\\\" # not a comment\\\\\" # c\nb: 1\n---\n"
        let second = try #require(FrontmatterEditing.setting(.text("nova"), for: "a", in: escaped))
        #expect(second == "---\na: nova # c\nb: 1\n---\n")
    }

    @Test func anApostropheInsideAPlainValueOpensNoQuote() throws {
        let text = "---\na: rock 'n' roll # c\nb: don't # d\nc: 1\n---\n"
        let first = try #require(FrontmatterEditing.setting(.text("nova"), for: "a", in: text))
        #expect(first.contains("a: nova # c\nb: don't # d\n"))
        let second = try #require(FrontmatterEditing.setting(.text("nova"), for: "b", in: text))
        #expect(second.contains("b: nova # d\nc: 1\n"))
    }

    @Test func aQuestionMarkLineInsideAQuotedScalarIsNotAComplexKey() throws {
        let text = "---\na: \"hello\n? world\nend\"\nb: 1\n---\n"
        let edited = try #require(FrontmatterEditing.setting(.number("2"), for: "b", in: text))
        #expect(edited == "---\na: \"hello\n? world\nend\"\nb: 2\n---\n")
        let removed = try #require(FrontmatterEditing.removing("b", from: text))
        #expect(removed == "---\na: \"hello\n? world\nend\"\n---\n")
    }

    @Test func aMultilineQuotedValueWithAHashLineIsReplacedWholeOrNotAtAll() throws {
        let text = "---\na: 'one\n# two\n? three'\nb: 1\n---\n"
        // The `? three'` line may be a complex key as far as a line can tell: the property is not edited, its
        // neighbour is.
        #expect(FrontmatterEditing.setting(.text("nova"), for: "a", in: text) == nil)
        let edited = try #require(FrontmatterEditing.setting(.number("2"), for: "b", in: text))
        #expect(edited == "---\na: 'one\n# two\n? three'\nb: 2\n---\n")
        let plain = "---\na: 'one\n# two\nthree'\nb: 1\n---\n"
        #expect(FrontmatterEditing.setting(.text("nova"), for: "a", in: plain) == "---\na: nova\nb: 1\n---\n")
    }

    @Test func aBlockScalarWithQuestionMarkAndHashLinesIsNotMisread() throws {
        let text = "---\na: |\n  ? x\n  # x\n  tail\nb: 1\nc: >-\n  ? y\nd: 2\n---\n"
        let edited = try #require(FrontmatterEditing.setting(.number("2"), for: "b", in: text))
        #expect(edited == "---\na: |\n  ? x\n  # x\n  tail\nb: 2\nc: >-\n  ? y\nd: 2\n---\n")
        let replaced = try #require(FrontmatterEditing.setting(.text("nova"), for: "a", in: text))
        #expect(replaced == "---\na: nova\nb: 1\nc: >-\n  ? y\nd: 2\n---\n")
        let last = try #require(FrontmatterEditing.setting(.number("3"), for: "d", in: text))
        #expect(last.contains("  ? y\nd: 3\n"))
    }

    @Test func aComplexKeyBlocksOnlyItsOwnProperty() throws {
        let text = "---\n? k\n: 1\nc: 2\n---\n"
        #expect(FrontmatterEditing.setting(.number("3"), for: "k", in: text) == nil)
        #expect(FrontmatterEditing.removing("k", from: text) == nil)
        let edited = try #require(FrontmatterEditing.setting(.number("3"), for: "c", in: text))
        #expect(edited == "---\n? k\n: 1\nc: 3\n---\n")
        let bare = "---\n?\n  a\n: 1\nc: 2\n---\n"
        #expect(FrontmatterEditing.setting(.number("3"), for: "a", in: bare) == nil)
        let other = try #require(FrontmatterEditing.removing("c", from: bare))
        #expect(other == "---\n?\n  a\n: 1\n---\n")
        // The property before a complex key is the one whose lines end with the `?`.
        let before = "---\nc: 2\n?\n  a\n: 1\n---\n"
        #expect(FrontmatterEditing.setting(.number("3"), for: "c", in: before) == nil)
    }

    @Test func removingTheOnlyPropertyOfAFrontmatterWithBlankLinesRemovesIt() throws {
        let removed = try #require(FrontmatterEditing.removing("a", from: "---\n\na: 1\n\n---\nB\n"))
        #expect(removed == "B\n")
    }

    @Test func aMultilineValueIsReplacedWholeAndNothingElse() throws {
        let text = """
            ---
            a: 1
            body: |
              first
              # not a comment
              last

            # real comment
            tags:
            - x
            - y
            nested:
              k: v
              l: w
            z: 2
            ---

            """
        let block = try #require(FrontmatterEditing.setting(.text("short"), for: "body", in: text))
        #expect(block.contains("body: short\n\n# real comment\ntags:"))
        #expect(!block.contains("first") && !block.contains("not a comment"))
        let tags = try #require(FrontmatterEditing.setting(.tags(["q"]), for: "tags", in: text))
        #expect(tags.contains("tags: [q]\nnested:\n  k: v\n  l: w\nz: 2\n"))
        #expect(tags.contains("# real comment\ntags: [q]"))
        let nested = try #require(FrontmatterEditing.setting(.text("nn"), for: "nested", in: text))
        #expect(nested.contains("nested: nn\nz: 2\n"))
        #expect(nested.contains("  last\n\n# real comment"))
    }

    @Test func removingTheLastPropertyKeepsAComment() throws {
        let removed = try #require(FrontmatterEditing.removing("a", from: "---\n# keep\na: 1\n---\nB\n"))
        #expect(removed == "---\n# keep\n---\nB\n")
    }

    @Test func invalidKeysAreRefused() {
        for key in ["", "a:b", "#x", " a", "[k]"] {
            #expect(FrontmatterEditing.setting(.text("v"), for: key, in: note) == nil, "\(key.debugDescription)")
        }
        #expect(FrontmatterEditing.isValidKey("due date"))
    }

    @Test func linksAreRecognized() {
        #expect(FrontmatterEditing.isLink("[[Note]]"))
        #expect(FrontmatterEditing.isLink("https://example.com"))
        #expect(!FrontmatterEditing.isLink("plain"))
    }

    // MARK: The open editor

    @MainActor @Test func theChangeIsAnEditOfTheOpenEditorThatIsSaved() async throws {
        let folder = try TempFolder()
        try folder.write("A.md", "---\ntitle: A\n---\nBody\n")
        let vault = try Vault.open(at: folder.url)
        let open = OpenNote(
            vault: vault, path: "A.md", text: try vault.readNote(at: "A.md"), autosaveDelay: .milliseconds(30))
        let buffer = UserEditBuffer()
        buffer.session = open.editor
        open.editor.attach(buffer)
        #expect(open.editProperties { FrontmatterEditing.setting(.text("B"), for: "title", in: $0) })
        #expect(buffer.text == "---\ntitle: B\n---\nBody\n")
        #expect(open.isDirty)
        // The same change again is no edit.
        #expect(!open.editProperties { FrontmatterEditing.setting(.text("B"), for: "title", in: $0) })
        open.saveNow()
        for _ in 0..<100 where open.status != .saved { try await Task.sleep(for: .milliseconds(50)) }
        #expect(open.status == .saved)
        let onDisk = try String(contentsOf: folder.url.appendingPathComponent("A.md"), encoding: .utf8)
        #expect(onDisk == "---\ntitle: B\n---\nBody\n")
        open.editor.detach()
    }
}

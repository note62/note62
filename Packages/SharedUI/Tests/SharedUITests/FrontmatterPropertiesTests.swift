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

    @Test func crlfTextKeepsItsLineEndings() throws {
        let text = "---\r\ntitle: A\r\n---\r\nBody\r\n"
        let updated = try #require(FrontmatterEditing.setting(.text("B"), for: "title", in: text))
        #expect(updated == "---\r\ntitle: B\r\n---\r\nBody\r\n")
        let added = try #require(FrontmatterEditing.setting(.bool(true), for: "x", in: text))
        #expect(added == "---\r\ntitle: A\r\nx: true\r\n---\r\nBody\r\n")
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

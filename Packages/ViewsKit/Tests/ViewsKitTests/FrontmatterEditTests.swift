import Foundation
import MarkdownKit
import Testing
import VaultKit

@testable import ViewsKit

/// Edits of the frontmatter against golden files (`Golden/<name>.input.md` becomes `<name>.expected.md`, byte for
/// byte): only the lines of the edited key change.
@Suite struct FrontmatterEditTests {
    private func set(_ key: String, _ value: ViewValue?, expected: PropertyExpectation = .any) -> ViewEdit {
        .setProperty(notePath: "golden.md", key: key, value: value, expected: expected)
    }

    private var cases: [(name: String, edits: [ViewEdit])] {
        [
            ("scalar-with-comment", [set("status", .text("done"))]),
            ("flow-list", [set("tags", .list([.text("x"), .text("y z"), .text("č")]))]),
            ("block-list-stays-block", [set("tags", .list([.text("a"), .text("b c"), .text("d, e")]))]),
            ("add-key", [set("priority", .number(2))]),
            ("remove-key", [set("status", nil)]),
            ("create-frontmatter", [set("status", .text("active"))]),
            ("quoting", [set("title", .text("Obsah: \"x\" # y")), set("code", .text("007"))]),
            ("unicode", [set("název", .text("Žluťoučký kůň ěščřžýáíé"))]),
            ("set-empty", [set("due", .empty)]),
            ("multiline-scalar", [set("note", .text("short"))]),
            (
                "typed-values",
                [
                    set("price", .number(12.5)), set("done", .bool(true)),
                    set("due", .date(ViewDate(day: day(2026, 12, 24)))), set("link", .link("Plán zahrady")),
                ]
            ),
            ("quoted-key", [set("my key", .number(2)), set("other key", .text("new"))]),
            ("only-frontmatter-no-newline", [set("a", .number(2))]),
            ("crlf", [set("status", .text("done")), set("priority", .number(1))]),
            ("body-unchanged-with-dashes", [set("status", .text("done"))]),
        ]
    }

    private func golden(_ name: String, _ kind: String) throws -> String {
        try String(
            contentsOf: TestVault.goldenDirectory.appendingPathComponent("\(name).\(kind).md"), encoding: .utf8)
    }

    @Test func goldenFilesAreProducedByteForByte() throws {
        for item in cases {
            var text = try golden(item.name, "input")
            for edit in item.edits { text = try ViewEditor.apply(edit, to: text) }
            #expect(text == (try golden(item.name, "expected")), "\(item.name)")
        }
    }

    @Test func goldenFilesThroughTheVault() throws {
        // The note keeps its line endings and a missing final newline (issue 252): such a case is the golden file byte
        // for byte; for the others the end of the file is normalized to one newline.
        let env = try TestVault(copyingFixture: false)
        let editor = ViewEditor(vault: env.vault)
        for item in cases {
            try env.write("golden.md", try golden(item.name, "input"))
            let before = try env.readData("golden.md")
            let changed = try item.edits.map { try editor.apply($0) }
            let input = try golden(item.name, "input")
            let expectedText = try golden(item.name, "expected")
            let keeps = item.name == "crlf" || !input.hasSuffix("\n")
            let expected = keeps ? expectedText : NoteText.normalized(expectedText)
            let after = try env.readData("golden.md")
            #expect(after == Data(expected.utf8), "\(item.name)")
            #expect(changed.contains(true))
            #expect(before != after)
        }
    }

    @Test func aRepeatedEditChangesNothingAndWritesNothing() throws {
        let env = try TestVault(copyingFixture: false)
        let editor = ViewEditor(vault: env.vault)
        let original = "---\nstatus: active   # c\n---\n\nBody\n"
        try env.write("a.md", original)
        let edit = ViewEdit.setProperty(notePath: "a.md", key: "status", value: .text("done"), expected: .any)
        #expect(try editor.apply(edit) == true)
        let modified =
            try FileManager.default.attributesOfItem(atPath: env.url("a.md").path)[.modificationDate] as? Date
        #expect(try editor.apply(edit) == false)
        #expect(
            try FileManager.default.attributesOfItem(atPath: env.url("a.md").path)[.modificationDate] as? Date
                == modified)
        let same = ViewEdit.setProperty(
            notePath: "a.md", key: "status", value: .text("done"), expected: .value(.text("done")))
        #expect(try editor.apply(same) == false)
    }

    @Test func everyOtherByteOfTheFixtureStaysTheSame() throws {
        let env = try TestVault()
        let editor = ViewEditor(vault: env.vault)
        let before = try env.read("Projects/Zahrada.md")
        try editor.apply(
            .setProperty(
                notePath: "Projects/Zahrada.md", key: "status", value: .text("done"), expected: .value(.text("active")))
        )
        let after = try env.read("Projects/Zahrada.md")
        #expect(
            after
                == before.replacingOccurrences(
                    of: "status: active   # rozpracováno", with: "status: done   # rozpracováno"))
        // The other notes were not touched at all.
        #expect(
            try env.read("Projects/Kolo.md")
                == (try String(
                    contentsOf: TestVault.fixture.appendingPathComponent("Projects/Kolo.md"), encoding: .utf8)))
    }

    // MARK: Values that need care

    @Test func textsThatLookLikeOtherTypesStayTexts() throws {
        for text in [
            "007", "true", "null", "1e3", "~", "yes", "- x", "[a]", "{a}", "*a", "!x", "@x", "%x", "a: b", "a #b",
            " lead", "trail ", "x:", "?", "|", ">", "'q'", "\"q\"", "tab\there", "line\nbreak", "ünï", "\u{1F600}",
            "a,b",
        ] {
            let result = try FrontmatterEditor.set(
                .text(text), forKey: "k", expected: .any, in: "---\nk: old\nother: 1\n---\n")
            let frontmatter = try #require(MarkdownDocument(result).frontmatter)
            #expect(frontmatter.error == nil, "\(text.debugDescription)")
            #expect(frontmatter.entries.count == 2, "\(text.debugDescription)")
            #expect(
                ViewValue(try #require(frontmatter["k"])) == ViewValue.text(text).normalized, "\(text.debugDescription)"
            )
            #expect(frontmatter["other"] == .integer(1))
        }
    }

    @Test func valuesOfEveryTypeReadBackAsThemselves() throws {
        let values: [ViewValue] = [
            .text("Ahoj"), .number(0), .number(-3), .number(2.5), .number(1_000_000), .bool(true), .bool(false),
            .date(ViewDate(day: day(2026, 12, 10))),
            .date(ViewDate(day: day(2026, 12, 10), secondOfDay: 3600 * 9 + 60 * 30)),
            .link("Plán"), .list([]), .list([.text("a"), .number(1), .text("b, c"), .link("X")]), .empty,
            .text("2026-12-10"),
        ]
        for value in values {
            let result = try FrontmatterEditor.set(value, forKey: "k", expected: .any, in: "---\na: 1\n---\nbody\n")
            let frontmatter = try #require(MarkdownDocument(result).frontmatter)
            #expect(ViewValue(try #require(frontmatter["k"])) == value.normalized, "\(value)")
            #expect(frontmatter["a"] == .integer(1))
            #expect(result.hasSuffix("---\nbody\n"))
        }
    }

    @Test func editingAKeyThatAnotherKeyPrefixes() throws {
        let text = "---\nstatus: a\nstatus2: b\nsta: c\n---\n"
        let result = try FrontmatterEditor.set(.text("z"), forKey: "status", expected: .any, in: text)
        #expect(result == "---\nstatus: z\nstatus2: b\nsta: c\n---\n")
    }

    @Test func aValueWithAnUnclosedFrontmatterIsNotEdited() throws {
        // Without a closing line there is no frontmatter, so a new one is created in front of the text.
        let result = try FrontmatterEditor.set(.text("x"), forKey: "k", expected: .any, in: "---\na: 1\nbody\n")
        #expect(result == "---\nk: x\n---\n---\na: 1\nbody\n")
    }

    // MARK: Refusals

    @Test func refusesAnInvalidFrontmatter() throws {
        let text = "---\nstatus: [unclosed\n---\nBody\n"
        #expect {
            try FrontmatterEditor.set(.text("x"), forKey: "status", expected: .any, in: text)
        } throws: { error in
            guard case ViewEditError.invalidFrontmatter(_, let line, _) = error else { return false }
            return line >= 0
        }
    }

    @Test func refusesNestedValuesAndBadKeys() throws {
        let nested = "---\nmeta:\n  a: 1\nlist:\n  - k: v\n---\n"
        #expect(throws: ViewEditError.structuredValue(key: "meta")) {
            try FrontmatterEditor.set(.text("x"), forKey: "meta", expected: .any, in: nested)
        }
        #expect(throws: ViewEditError.structuredValue(key: "list")) {
            try FrontmatterEditor.set(.text("x"), forKey: "list", expected: .any, in: nested)
        }
        for key in ["", " x", "x ", "a\nb"] {
            #expect(throws: ViewEditError.invalidKey(key)) {
                try FrontmatterEditor.set(.text("x"), forKey: key, expected: .any, in: nested)
            }
        }
        #expect(throws: ViewEditError.structuredValue(key: "k")) {
            try FrontmatterEditor.set(.number(.nan), forKey: "k", expected: .any, in: nested)
        }
    }

    @Test func refusesAStaleEdit() throws {
        let text = "---\nstatus: active\n---\n"
        #expect(throws: ViewEditError.stale("status")) {
            try FrontmatterEditor.set(.text("done"), forKey: "status", expected: .value(.text("idea")), in: text)
        }
        #expect(throws: ViewEditError.stale("status")) {
            try FrontmatterEditor.set(
                .text("done"), forKey: "status", expected: .value(.text("idea")), in: "# No frontmatter\n")
        }
        // An expected empty value matches a missing key.
        let created = try FrontmatterEditor.set(
            .text("done"), forKey: "status", expected: .value(.empty), in: "# No frontmatter\n")
        #expect(created == "---\nstatus: done\n---\n# No frontmatter\n")
        #expect(try FrontmatterEditor.set(nil, forKey: "missing", expected: .any, in: text) == text)
    }

    @Test func nothingIsWrittenWhenAnEditFails() throws {
        let env = try TestVault(copyingFixture: false)
        let original = "---\nstatus: [unclosed\n---\nBody\n"
        try env.write("bad.md", original)
        let edit = ViewEdit.setProperty(notePath: "bad.md", key: "status", value: .text("x"), expected: .any)
        #expect(throws: ViewEditError.self) { try ViewEditor(vault: env.vault).apply(edit) }
        #expect(try env.read("bad.md") == original)
        #expect(throws: VaultError.self) {
            try ViewEditor(vault: env.vault).apply(
                .setProperty(notePath: "missing.md", key: "a", value: .text("b"), expected: .any))
        }
    }

    // MARK: Many edits

    @Test func severalEditsOfOneNoteAreWrittenOnce() throws {
        let env = try TestVault(copyingFixture: false)
        try env.write("a.md", "---\nx: 1\ny: 2\n---\nBody\n")
        try env.write("b.md", "---\nx: 1\n---\n")
        let edits: [ViewEdit] = [
            .setProperty(notePath: "a.md", key: "x", value: .number(10), expected: .value(.number(1))),
            .setProperty(notePath: "b.md", key: "x", value: .number(20), expected: .value(.number(99))),  // stale
            .setProperty(notePath: "a.md", key: "y", value: .number(30), expected: .any),
            .setProperty(notePath: "missing.md", key: "x", value: .number(1), expected: .any),
        ]
        let outcomes = ViewEditor(vault: env.vault).apply(edits)
        #expect(outcomes.count == 4)
        if case .success(let changed) = outcomes[0].result {
            #expect(changed)
        } else {
            Issue.record("first edit failed")
        }
        if case .failure(let error) = outcomes[1].result {
            #expect(error as? ViewEditError == .stale("x"))
        } else {
            Issue.record("expected a stale edit")
        }
        if case .success(let changed) = outcomes[2].result {
            #expect(changed)
        } else {
            Issue.record("third edit failed")
        }
        if case .failure(let error) = outcomes[3].result {
            #expect(error is VaultError)
        } else {
            Issue.record("expected a missing note")
        }
        #expect(try env.read("a.md") == "---\nx: 10\ny: 30\n---\nBody\n")
        #expect(try env.read("b.md") == "---\nx: 1\n---\n")
    }

    @Test func bulkEditSetsAValueOnManyRows() async throws {
        let env = try TestVault()
        let engine = try await env.engine()
        let definition = try parseDefinition(
            "type: table\nsource: folder:Projects\ncolumns: [title, status]\nfilter: status = idea")
        guard case .table(let table) = try await engine.evaluate(definition) else {
            Issue.record("not a table")
            return
        }
        #expect(table.rowCount == 2)
        let edits = table.rows.map {
            ViewEdit.setProperty(
                notePath: $0.path, key: "status", value: .text("active"), expected: .value(.text("idea")))
        }
        let outcomes = ViewEditor(vault: env.vault).apply(edits)
        #expect(outcomes.allSatisfy { if case .success(true) = $0.result { true } else { false } })
        #expect(try env.read("Projects/Kolo.md").contains("status: active\n"))
        #expect(try env.read("Projects/Archiv/Starý nápad.md").contains("status: active\n"))
    }

    @Test func hashLinesInsideAMultilineValueAreNotComments() throws {
        let text = "---\nnote: |\n  one\n  # not a comment\n# a comment\nother: 1\n---\nbody\n"
        let set = try FrontmatterEditor.set(.text("x"), forKey: "note", expected: .any, in: text)
        #expect(set == "---\nnote: x\n# a comment\nother: 1\n---\nbody\n")
        let removed = try FrontmatterEditor.set(nil, forKey: "note", expected: .any, in: text)
        #expect(removed == "---\n# a comment\nother: 1\n---\nbody\n")
        let quoted = "---\nnote: \"one\n  # still text\"\nother: 1\n---\n"
        #expect(
            try FrontmatterEditor.set(.text("y"), forKey: "note", expected: .any, in: quoted)
                == "---\nnote: y\nother: 1\n---\n")
    }

    @Test func removingAnAbsentKeyFromANoteWithoutFrontmatterIsANoOp() throws {
        let text = "# Title\n\nBody\n"
        let anything = try FrontmatterEditor.set(nil, forKey: "status", expected: .any, in: text)
        #expect(anything == text)
        let empty = try FrontmatterEditor.set(nil, forKey: "status", expected: .value(.empty), in: text)
        #expect(empty == text)
        // An expectation of a value that is not there is still stale.
        #expect(throws: ViewEditError.self) {
            try FrontmatterEditor.set(nil, forKey: "status", expected: .value(.text("x")), in: text)
        }
    }
}

@Suite struct BrokenHeaderEditTests {
    @Test(arguments: ["---\nid: c\nBody\n", "id: c\n---\nBody\n", "\u{2014}\nid: c\n\u{2014}\n"])
    func noHeaderGoesAboveABrokenOne(text: String) {
        #expect(throws: ViewEditError.self) {
            try FrontmatterEditor.set(.text("x"), forKey: "status", expected: .any, in: text)
        }
    }
}

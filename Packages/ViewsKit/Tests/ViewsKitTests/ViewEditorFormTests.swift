import Foundation
import TasksKit
import Testing
import VaultKit

@testable import ViewsKit

/// What an edit of a view leaves of a note that was written by another editor: the BOM and the line endings stay, only
/// the edited lines change (issue 252, docs/01 and docs/18).
@Suite struct ViewEditorFormTests {
    private let bom = "\u{FEFF}"

    private func note(bom hasBOM: Bool, eol: String) -> String {
        let lines = [
            "---", "title: Plan", "zeta: 1", "# comment", "---", "# Heading", "- [ ] Call @2026-12-24", "- [ ] Second",
            "Last line",
        ]
        return (hasBOM ? bom : "") + lines.map { $0 + eol }.joined()
    }

    private func replacing(_ text: String, _ old: String, _ new: String) -> String {
        text.replacingOccurrences(of: old, with: new)
    }

    private struct Variant {
        let name: String
        let bom: Bool
        let eol: String
    }

    private let variants = [
        Variant(name: "LF", bom: false, eol: "\n"), Variant(name: "CRLF", bom: false, eol: "\r\n"),
        Variant(name: "BOM and LF", bom: true, eol: "\n"), Variant(name: "BOM and CRLF", bom: true, eol: "\r\n"),
    ]

    @Test func aPropertySetKeepsTheFormOfTheNote() throws {
        for variant in variants {
            let env = try TestVault(copyingFixture: false)
            let original = note(bom: variant.bom, eol: variant.eol)
            try env.write("a.md", original)
            let edit = ViewEdit.setProperty(notePath: "a.md", key: "zeta", value: .number(2), expected: .any)
            let value1 = try ViewEditor(vault: env.vault).apply(edit)
            #expect(value1)
            #expect(
                try env.readData("a.md") == Data(replacing(original, "zeta: 1", "zeta: 2").utf8), "\(variant.name)")
        }
    }

    @Test func aNewPropertyGetsTheEndingOfTheNote() throws {
        for variant in variants {
            let env = try TestVault(copyingFixture: false)
            let original = note(bom: variant.bom, eol: variant.eol)
            try env.write("a.md", original)
            let edit = ViewEdit.setProperty(notePath: "a.md", key: "status", value: .text("done"), expected: .any)
            let value2 = try ViewEditor(vault: env.vault).apply(edit)
            #expect(value2)
            let data = try env.readData("a.md")
            #expect(data.starts(with: Array(bom.utf8)) == variant.bom, "\(variant.name)")
            // The new line is where the editor of frontmatter puts it; whatever the place, it ends like the others.
            let bytes = Array(data)
            let newlines = bytes.filter { $0 == 0x0A }.count
            let crlf = zip(bytes, bytes.dropFirst()).filter { $0 == 0x0D && $1 == 0x0A }.count
            #expect(crlf == (variant.eol == "\r\n" ? newlines : 0), "\(variant.name): every ending is the same")
            #expect(bytes.filter { $0 == 0x0D }.count == crlf, "\(variant.name): no lone CR")
            let text = String(validating: [UInt8](data), as: UTF8.self) ?? ""  // keeps the BOM
            #expect(text.contains("status: done" + variant.eol), "\(variant.name)")
            // Everything that was there is still there, in the same order.
            #expect(
                text.replacingOccurrences(of: "status: done" + variant.eol, with: "") == original, "\(variant.name)")
        }
    }

    @Test func aTaskUpdateKeepsTheFormOfTheNote() throws {
        for variant in variants {
            let env = try TestVault(copyingFixture: false)
            let original = note(bom: variant.bom, eol: variant.eol)
            try env.write("a.md", original)
            let edit = ViewEdit.updateTask(
                notePath: "a.md", line: 6, expectedSource: "- [ ] Call @2026-12-24",
                change: .setState(.done, today: referenceToday))
            let value3 = try ViewEditor(vault: env.vault).apply(edit)
            #expect(value3)
            let expected = replacing(original, "- [ ] Call @2026-12-24", "- [x] Call @2026-12-24 done:2026-12-10")
            let value4 = try env.readData("a.md")
            #expect(value4 == Data(expected.utf8), "\(variant.name)")
        }
    }

    @Test func severalEditsOfOneNoteAreWrittenOnceInItsForm() throws {
        let env = try TestVault(copyingFixture: false)
        let original = note(bom: true, eol: "\r\n")
        try env.write("a.md", original)
        let outcomes = ViewEditor(vault: env.vault).apply([
            .setProperty(notePath: "a.md", key: "zeta", value: .number(2), expected: .any),
            .updateTask(
                notePath: "a.md", line: 7, expectedSource: "- [ ] Second",
                change: .setState(.done, today: referenceToday)),
        ])
        #expect(outcomes.allSatisfy { (try? $0.result.get()) == true })
        var expected = replacing(original, "zeta: 1", "zeta: 2")
        expected = replacing(expected, "- [ ] Second", "- [x] Second done:2026-12-10")
        let value5 = try env.readData("a.md")
        #expect(value5 == Data(expected.utf8))
    }

    @Test func aNoteWithMixedEndingsKeepsThemLineByLine() throws {
        let env = try TestVault(copyingFixture: false)
        let original = "---\r\ntitle: Plan\nzeta: 1\r\n---\n# Heading\r\nBody\n"
        try env.write("a.md", original)
        let edit = ViewEdit.setProperty(notePath: "a.md", key: "zeta", value: .number(2), expected: .any)
        let value6 = try ViewEditor(vault: env.vault).apply(edit)
        #expect(value6)
        let value7 = try env.readData("a.md")
        #expect(value7 == Data(replacing(original, "zeta: 1", "zeta: 2").utf8))
    }
}

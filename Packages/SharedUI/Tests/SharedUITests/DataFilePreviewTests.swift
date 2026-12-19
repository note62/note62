import EditorKit
import Foundation
import Testing
import VaultKit

@testable import SharedUI

/// JSON and YAML files in the editor (#832): the preview is a tree, a broken file gets a strip with the line above
/// its source, "Format JSON" rewrites a valid file, and the lines at the end of a file are saved as they are.
@MainActor
@Suite struct DataFilePreviewTests {
    private func open(_ path: String, _ text: String, in folder: TempFolder) throws -> OpenNote {
        try folder.write(path, text)
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(vault: vault, path: path, text: text, autosaveDelay: .milliseconds(40))
        note.editor.attach(FakeBuffer())
        return note
    }

    @Test func aJSONFileIsShownAsATree() throws {
        let note = try open("a.json", "{\"name\": \"Note\", \"tags\": [1, 2]}\n", in: try TempFolder())
        #expect(note.previewSource.contains("<details open"))
        #expect(note.previewSource.contains("name"))
        #expect(!note.previewSource.contains("```"))
        // the page needs the lines of the file for Option-click and the scrolling that follows the editor
        #expect(note.previewSource.contains("data-line=\"0\" data-line-end=\"1\""))
        #expect(note.sourceLine(ofPreviewLine: 0) == 0)
    }

    @Test func aBrokenJSONFileGetsAStripWithTheLineAndItsSource() throws {
        let note = try open("a.json", "{\n  \"a\": 1,\n  \"b\": \n}\n", in: try TempFolder())
        let preview = note.previewSource
        #expect(preview.contains("n62-data-error"))
        #expect(preview.contains("Error on line 4"))
        #expect(preview.contains("<pre class=\"n62-data-source\" data-line=\"2\" data-line-end=\"6\">"))
        // two lines of the strip are in front of the source: the line of the preview is moved back to the file
        #expect(note.sourceLine(ofPreviewLine: 3) == 1)
        #expect(note.sourceLine(ofPreviewLine: 0) == 0)
        #expect(DataPreview.jsonError(in: note.text)?.line == 4)
    }

    @Test func anHTMLFileIsShownAsItsColoredSourceWithoutAnError() throws {
        let note = try open("a.html", "<p>\n  <b class=\"x\">1</b>\n</div>\n", in: try TempFolder())
        // HTML is read leniently: a stray closing tag is no error
        #expect(!note.previewSource.contains("n62-data-error"))
        #expect(note.previewSource.hasPrefix("<pre class=\"n62-data-xml\" data-line=\"0\" data-line-end=\"3\""))
        #expect(note.previewSource.contains("<span style=\"color:var(--n62-accent);font-weight:600;\">&lt;b</span>"))
        #expect(note.dataFile == .html)
        #expect(!note.canFormatJSON)
    }

    @Test func anXMLFileIsShownAsItsColoredSource() throws {
        let note = try open("a.xml", "<a>\n  <b/>\n</a>\n", in: try TempFolder())
        #expect(note.previewSource.hasPrefix("<pre class=\"n62-data-xml\" data-line=\"0\" data-line-end=\"3\""))
        #expect(note.previewSource.contains("<span style=\"color:var(--n62-accent);font-weight:600;\">&lt;b</span>"))
        #expect(!note.previewSource.contains("```"))
        // the lines of the page are the lines of the file (no data-fence: no fence line in front of the code)
        #expect(!note.previewSource.contains("data-fence"))
        #expect(note.sourceLine(ofPreviewLine: 2) == 2)
        #expect(note.dataFile == .xml)
        #expect(!note.canFormatJSON)
    }

    @Test func aBrokenXMLFileGetsAStripWithTheLineAndItsSource() throws {
        let note = try open("a.xml", "<a>\n  <b>\n  </c>\n</a>\n", in: try TempFolder())
        #expect(note.previewSource.contains("n62-data-error"))
        #expect(note.previewSource.contains("Error on line 3"))
        #expect(note.previewSource.contains("n62-data-xml"))
        // the colored block stands on the line of the preview after the strip and the blank line, as the source of JSON
        #expect(note.previewSource.contains("data-line=\"2\" data-line-end=\"6\""))
        #expect(note.sourceLine(ofPreviewLine: 4) == 2)
        #expect(note.previewScrollLine(ofSourceLine: 1.5) == 3.5)
    }

    @Test func theScrollOfTheTwoSidesIsShiftedByTheStripOfAnError() throws {
        let broken = try open("a.json", "{\n\"a\": ,\n}\n", in: try TempFolder())
        #expect(broken.previewScrollLine(ofSourceLine: 1.5) == 3.5)
        #expect(broken.sourceScrollLine(ofPreviewLine: 3.5) == 1.5)
        #expect(broken.sourceScrollLine(ofPreviewLine: 1) == 0)
        let valid = try open("b.json", "{\n\"a\": 1\n}\n", in: try TempFolder())
        #expect(valid.previewScrollLine(ofSourceLine: 1.5) == 1.5)
        #expect(valid.sourceScrollLine(ofPreviewLine: 1.5) == 1.5)
    }

    @Test func formatJSONLandsAlsoWhileTheEditorIsOnlyCoveredByThePreview() throws {
        let folder = try TempFolder()
        try folder.write("a.json", "{\"a\":1}\n")
        let vault = try Vault.open(at: folder.url)
        let note = OpenNote(vault: vault, path: "a.json", text: "{\"a\":1}\n", autosaveDelay: .milliseconds(40))
        let buffer = CoveredBuffer()
        buffer.text = note.text
        note.editor.attach(buffer)
        #expect(note.formatJSON() == nil)
        #expect(note.editor.text == "{\n  \"a\": 1\n}\n")
    }

    @Test func theLandingOfTheModeSwitchShiftsTheLinesByTheStripOfAnError() async throws {
        let folder = try TempFolder()
        try folder.write("a.json", "{\n\"a\": ,\n}\n")
        try folder.write("b.json", "{\n\"a\": 1\n}\n")
        let session = try await scenarioSession(folder)
        defer { session.stop() }
        let host = PreviewHost()
        host.attach(session)
        session.open("a.json")
        #expect(await eventually { session.openNote?.path == "a.json" })
        #expect(host.editorTopLine(forPreviewLine: 3.5) == 1.5)
        #expect(host.previewLine(forEditorLine: 1.5) == 3.5)
        session.open("b.json")
        #expect(await eventually { session.openNote?.path == "b.json" })
        #expect(host.editorTopLine(forPreviewLine: 3.5) == 3.5)
        #expect(host.previewLine(forEditorLine: 1.5) == 1.5)
    }

    @Test func aYAMLFileWithSeveralDocumentsShowsEachOne() throws {
        let note = try open("a.yml", "---\na: 1\n---\nb: 2\n", in: try TempFolder())
        #expect(note.previewSource.components(separatedBy: "<div class=\"n62-data-tree\"").count - 1 == 2)
        #expect(note.previewSource.contains("data-line=\"3\" data-line-end=\"4\""))
    }

    @Test func aBrokenYAMLFileGetsAStrip() throws {
        let note = try open("a.yaml", "a: [1, 2\nb: 3\n", in: try TempFolder())
        #expect(note.previewSource.contains("n62-data-error"))
        #expect(note.previewSource.contains("<pre class=\"n62-data-source\""))
    }

    @Test func aFileOverTheOldLimitIsStillATree() throws {
        // 900 KB, over the 512 KB that was the limit before (#876)
        let text = "[" + String(repeating: "1,", count: 450_000) + "1]\n"
        let note = try open("big.json", text, in: try TempFolder())
        #expect(note.previewSource.contains("n62-data-tree"))
        #expect(!note.previewSource.contains("n62-data-notice"))
    }

    @Test func aFileOverTheLimitGetsAStripAndItsSource() throws {
        let text = "[" + String(repeating: "1,", count: DataTreeHTMLLimit.bytes) + "1]\n"
        let note = try open("big.json", text, in: try TempFolder())
        let preview = note.previewSource
        #expect(preview.contains("n62-data-notice"))
        #expect(!preview.contains("n62-data-tree"))
        // too big to be colored: a plain block of code after the strip and its blank line
        #expect(preview.contains("\n\n```json\n[1,1,"))
        #expect(note.sourceLine(ofPreviewLine: 3) == 1)
    }

    @Test func theSourceOfAFileThatIsNotATreeKeepsTheIndentOfEveryLine() throws {
        // a broken file small enough to be colored: many levels, every line indented, a U+2028 inside a string
        var lines = ["{", "  \"items\": ["]
        for index in 0..<9 {
            lines += ["    {", "      \"id\": \(index),", "      \"text\": \"x\u{2028}y\"", "    },"]
        }
        lines += ["    {}", "  ]", "}"]
        let broken = lines.joined(separator: "\n") + "\n,\n"
        let note = try open("a.json", broken, in: try TempFolder())
        let preview = note.previewSource
        #expect(preview.contains("n62-data-error"))
        let start = try #require(preview.range(of: "<code>"))
        let end = try #require(preview.range(of: "</code>"))
        let html = String(preview[start.upperBound..<end.lowerBound])
        let text = html.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"")
        let shown = text.components(separatedBy: "\n")
        let source = broken.replacingOccurrences(of: "\u{2028}", with: "⏎").components(separatedBy: "\n").dropLast()
        #expect(Array(shown) == Array(source))
        #expect(shown.contains("      \"id\": 3,"))
        #expect(!preview.contains("\u{2028}"))
        // colored: keys, numbers, and the strings are their own elements
        #expect(html.contains("<span style=\"color:var(--n62-text);font-weight:600;\">&quot;id&quot;</span>"))
    }

    @Test func theSourceOfAYAMLFileIsColoredAndKeepsItsIndent() throws {
        let broken = "# note\nroot:\n  list:\n    - name: \"a\" # why\n      size: 12\n  flag: true\n  bad: [1\n"
        let preview = try open("a.yaml", broken, in: try TempFolder()).previewSource
        let start = try #require(preview.range(of: "<code>"))
        let end = try #require(preview.range(of: "</code>"))
        let text = preview[start.upperBound..<end.lowerBound]
            .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&quot;", with: "\"")
        #expect(text == broken.dropLast())
        #expect(preview.contains("color:var(--n62-accent);\">&quot;a&quot;</span>"))
    }

    @Test func formatJSONRewritesAValidFileAndKeepsTheOrder() throws {
        let note = try open("a.json", "{\"b\":1,\"a\":[true,null]}\n", in: try TempFolder())
        #expect(note.canFormatJSON)
        #expect(note.formatJSON() == nil)
        #expect(note.text == "{\n  \"b\": 1,\n  \"a\": [\n    true,\n    null\n  ]\n}\n")
    }

    @Test func formatJSONLeavesABrokenFileAloneAndReportsTheError() throws {
        let broken = "{\n\"a\": 1,\n}\n"
        let note = try open("a.json", broken, in: try TempFolder())
        let error = note.formatJSON()
        #expect(error?.line == 3)
        #expect(note.text == broken)
    }

    @Test func formatJSONDoesNotApplyToYAMLOrNotes() throws {
        let yaml = try open("a.yaml", "a: 1\n", in: try TempFolder())
        #expect(!yaml.canFormatJSON)
        #expect(yaml.formatJSON() == nil)
        #expect(yaml.text == "a: 1\n")
    }

    @Test func theLinesAtTheEndOfAYAMLFileAreSavedAsTheyAre() throws {
        let folder = try TempFolder()
        let note = try open("a.yaml", "t: |+\n  x\n\n", in: folder)
        let buffer = FakeBuffer()
        note.editor.attach(buffer)
        buffer.type("\n", in: note)
        note.flushNow()
        let onDisk = try String(contentsOf: folder.url.appendingPathComponent("a.yaml"), encoding: .utf8)
        #expect(onDisk == note.text)
        #expect(onDisk == "t: |+\n  x\n\n\n")
        // the file that was saved is not taken for a change from outside
        #expect(note.editor.conflict == nil)
    }
}

private enum DataTreeHTMLLimit {
    static let bytes = 2_700_000
}

/// An editor that is only covered by the preview: it refuses what the user would type, and takes the edits of the app.
@MainActor
private final class CoveredBuffer: EditorBuffer {
    var text = ""

    func replace(_ range: NSRange, with replacement: String) {
        text = (text as NSString).replacingCharacters(in: range, with: replacement)
    }

    func load(_ text: String) { self.text = text }

    func applyUserEdit(_ edit: TextEdit) {}

    func applyAppEdit(_ edit: TextEdit) { replace(edit.range, with: edit.replacement) }
}

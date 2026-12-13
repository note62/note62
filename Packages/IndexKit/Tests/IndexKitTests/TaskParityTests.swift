import Foundation
import Testing
import VaultKit

@testable import IndexKit
@testable import MarkdownKit
@testable import TasksKit

/// The editor (MarkdownKit) and the task list (TasksKit) have separate block scanners. They must find the same
/// tasks in every text, or a task the editor shows would be missing in the list (and the other way round).
private let fixtures = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")

/// The 0-based line of each checkbox of the editor.
private func editorTaskLines(_ text: String) -> [Int] {
    var lineStarts = [0]
    let units = Array(text.utf16)
    var i = 0
    while i < units.count {
        if units[i] == 0x0A || units[i] == 0x0D {
            if units[i] == 0x0D, i + 1 < units.count, units[i + 1] == 0x0A { i += 1 }
            lineStarts.append(i + 1)
        }
        i += 1
    }
    return MarkdownTokenizer(text).tokens.compactMap { token in
        guard case .taskCheckbox = token.kind else { return nil }
        var low = 0
        var high = lineStarts.count
        while low + 1 < high {
            let mid = (low + high) / 2
            if lineStarts[mid] <= token.range.lowerBound { low = mid } else { high = mid }
        }
        return low
    }
}

private func listTaskLines(_ text: String) -> [Int] { TaskItem.parseAll(in: text).map(\.lineNumber) }

private func expectSameTasks(_ text: String, _ name: String) {
    let editor = editorTaskLines(text)
    let list = listTaskLines(text)
    #expect(editor == list, "\(name): editor \(editor), list \(list) in \(text.debugDescription.prefix(200))")
}

/// The link labels a text defines: the editor and the task parser must agree, or a reference link is a link in one
/// and text in the other (a date in its text is a due date in the list and not in the editor).
private func expectSameLabels(_ text: String, _ name: String) {
    let editor = MarkdownTokenizer(text).definedLinkLabels
    let list = TaskItem.parseAllWithLabels(in: text).labels
    #expect(
        editor == list,
        "\(name): editor \(editor.sorted()), list \(list.sorted()) in \(text.debugDescription.prefix(200))")
}

private func sampleNotes() -> [(String, String)] {
    let root = fixtures.appendingPathComponent("SampleVault")
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
    return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "md" }.sorted { $0.path < $1.path }
        .compactMap { url in (try? String(contentsOf: url, encoding: .utf8)).map { (url.lastPathComponent, $0) } }
}

private func specExamples() -> [(String, String)] {
    let files = ["commonmark-0.31.2-spec.json", "gfm-0.29-extensions.json", "note62-extras.json"]
    return files.flatMap { file -> [(String, String)] in
        let url = fixtures.appendingPathComponent("Conformance").appendingPathComponent(file)
        guard let data = try? Data(contentsOf: url),
            let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }
        return list.compactMap { entry in
            guard let markdown = entry["markdown"] as? String, let number = entry["example"] as? Int else { return nil }
            return ("\(file) \(number)", markdown)
        }
    }
}

@Test func sampleVaultNotesHaveTheSameTasksInEditorAndList() {
    let notes = sampleNotes()
    #expect(notes.count > 20)
    for (name, text) in notes {
        expectSameTasks(text, name)
        expectSameLabels(text, name)
    }
}

@Test func specExamplesHaveTheSameTasksInEditorAndList() {
    let examples = specExamples()
    #expect(examples.count == 705)
    for (name, text) in examples {
        expectSameTasks(text, name)
        expectSameLabels(text, name)
        expectSameLabels("> " + text.replacingOccurrences(of: "\n", with: "\n> ") + "\n", name + " (quoted)")
        expectSameLabels("- [ ] a\n" + text, name + " (after a task)")
        // A task in front of, after and inside what the example opens (a list, a quote, a block that is still open).
        expectSameTasks("- [ ] before\n\n" + text, name + " (after a task)")
        expectSameTasks(text + "\n- [ ] after #t\n", name + " (task after)")
        expectSameTasks(text + "\n\n- [x] after\n- [ ] more\n", name + " (tasks after a blank line)")
        expectSameTasks("> " + text.replacingOccurrences(of: "\n", with: "\n> ") + "\n- [ ] out\n", name + " (quoted)")
    }
}

@Test func edgesHaveTheSameTasksInEditorAndList() {
    let edges = [
        "$$\n- [ ] inside\n$$\n- [ ] outside\n",
        "$$ ušetřeno #finance\n- [ ] zaplatit #byt\n[[Rozpočet]]\n",
        "$$$ ušetřeno #finance\n- [ ] zaplatit #byt\n",
        "$$\n- [ ] a\n\n- [ ] b\n$$\n- [ ] c\n",
        "$$ a $$\n- [ ] after one line\n$$ a $$ text\n- [ ] after inline\n",
        "> $$\n> - [ ] inside\n\n- [ ] after quote\n",
        "> $$\n> - [ ] inside\n> $$\n- [ ] after\n",
        "- $$\n  - [ ] inside\n  $$\n- [ ] after\n",
        "- $$ open\n\n- [ ] after the item\n",
        "$$\nopen\n\n```\n$$\n- [ ] a\n```\n- [ ] b\n",
        "```\n$$\n```\n- [ ] a\n$$\nx\n$$\n- [ ] b\n",
        "%% $$ %%\n- [ ] a\n$$\nx\n$$\n- [ ] b\n",
        "$$\n%%\n$$\n- [ ] a\n%%\n- [ ] b\n",
        "Title\n=====\n- [ ] a\n\nTitle\n---\n- [ ] b\n",
        "- [ ] a\n---\n- [ ] b\n- [ ] c\n===\n",
        "Text\n- [ ] a\n  ---\n  more\n",
        "[x]: /url\n- [ ] a\n[y]: /url \"t\"\n- [x]: hotovo\n- [ ]: no\n- [@]: x\n",
        "[Zdroj]: [[Kniha]]\n- [ ] a #t\n",
        "[^1]: Note\n\n- [ ] a [^1]\n[^2]: - [ ] b\n",
        "[a]: /u\n- [ ] [a] and [a][a] and [^x]\n",
        "- [ ] a\n  [x]: /url\n  - [ ] b\n",
        // Lazy continuation lines, `)` lists, ordered lists that start with another number, quotes of another width.
        "> - [ ] a\nlazy\n>   - [ ] b\n- [ ] c\n",
        "- [ ] a\nlazy\n  - [ ] b\n\nlazy\n  - [ ] c\n",
        "> a\n- [ ] b\n> a\n7. [ ] c\n> a\n# H\n- [ ] d\n",
        "> - [ ] a\n    lazy $$\n- [ ] b\n$$\n- [ ] c\n",
        "1) [ ] a\n2) [x] b\n   1) [ ] c\n10) x\n    - [ ] d\n   - [ ] e\n",
        "text\n2. [ ] a\n\n2. [ ] b\n- x\n3) [ ] c\n1) [ ] d\n",
        "   > > 1.  one\n>>\n>>     - [ ] two\n>>         - [ ] code\n",
        "- [ ] a\n[^1]: note\n- [ ] b\n> a\n[^2]: note\n- [ ] c\n",
    ]
    for (index, text) in edges.enumerated() {
        expectSameTasks(text, "edge \(index)")
        expectSameLabels(text, "edge \(index)")
    }
}

@Test func referenceLabelsAreTheSameInEditorAndList() {
    let texts = [
        "[Foo  Bar]: /u\n[ÉCOLE]: /u\n[straße]: /u \"t\"\n[e\u{301}]: /u\n",
        "[a]: <b c> 'x'\n[b]: /u (t)\n[c]:\n/u\n[d]: /u \"t\" x\n[e]: <>\n",
        "[a\\]b]: /u\n[a[b]: /u\n[ ]: /u\n[]: /u\n",
        "[^a]: note\n[^a b]: /u\n[^a]: /u\n",
        "[a]: [[Note]]\n[b]: ![[img.png]]\n[c]: [x](y)\n[d]: [[\n",
        "- [x]: done\n- [ ]: no\n- [@]: x\n- [-]: y\n- [ab]: /u\n  [q]: /u\n> [x]: /u\n",
        "Text\n[a]: /u\n\n```\n[b]: /u\n```\n    [c]: /u\n[d]: /u %% c\n",
        "- [ ] t [a][b]\n\n[b]: /u\n- item\n  [c]: /u\n",
    ]
    #expect(texts.filter { !MarkdownTokenizer($0).definedLinkLabels.isEmpty }.count >= 5)
    for (index, text) in texts.enumerated() { expectSameLabels(text, "labels \(index)") }
}

// MARK: What the index takes from a note with definitions, math and Note62 syntax

struct DefinitionIndexTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() throws {
        env = try TestVault()
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
    }

    private func write(_ path: String, _ text: String) async throws {
        try env.write(path, text)
        try await indexer.apply([.changed(path)])
    }

    @Test func aDefinitionDoesNotTakeLinksTagsAndTasksOfTheNote() async throws {
        try await write("kniha.md", "# Kniha\n")
        try await write(
            "a.md",
            """
            # Poznámka

            [Zdroj]: [[kniha]]

            [x]: #projekt
            - [x]: hotovo #hotovo
            - [ ] úkol #byt
            $$$ ušetřeno #finance
            - [ ] druhý úkol
            [[kniha]]
            """)
        let note = try #require(await index.note(atPath: "a.md"))
        let target = try #require(await index.note(atPath: "kniha.md"))
        // The wikilink in the target of a definition stays a link (a back link must not go away).
        let backlinks = try await index.backlinks(to: target.id)
        #expect(backlinks.count == 2)
        // `[x]: #projekt` is a definition with the destination `#projekt` (CommonMark), not a tag.
        let tags = try await index.tags().map(\.tag).sorted()
        #expect(tags == ["byt", "finance", "hotovo"])
        let tasks = try await index.tasks(inNote: note.id)
        #expect(tasks.count == 2)
    }

    @Test func anUnclosedMathLineKeepsTheEditorAndTheIndexTogether() async throws {
        let text = "$$ ušetřeno #finance\n- [ ] zaplatit #byt\n[[Rozpočet]]\n"
        try await write("b.md", text)
        let note = try #require(await index.note(atPath: "b.md"))
        #expect(try await index.tags().map(\.tag).sorted() == ["byt", "finance"])
        #expect(try await index.links(fromNote: note.id).count == 1)
        #expect(try await index.tasks(inNote: note.id).count == 1)
        expectSameTasks(text, "unclosed")
    }

    @Test func anEmbedInTheTargetOfADefinitionStaysInTheIndex() async throws {
        try await write("a.md", "# Poznámka\n\n[Zdroj]: ![[obr.png]]\n\n[Jiný]: [[Kniha]]\n")
        let note = try #require(await index.note(atPath: "a.md"))
        let links = try await index.links(fromNote: note.id)
        #expect(links.map(\.kind).sorted { "\($0)" < "\($1)" } == [.embed, .wikilink])
    }
}

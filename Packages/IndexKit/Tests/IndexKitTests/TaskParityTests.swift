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

/// The parent of each task of the editor: the nearest earlier task whose list item is still open on the line of the
/// task (every line between continues at least as many containers as the item of that task has).
private func editorParents(_ text: String) -> [Int?] {
    let infos = MarkdownTokenizer(text).lineInfos
    let lines = editorTaskLines(text)
    return lines.indices.map { index in
        let line = lines[index]
        return lines[..<index].indices.last { candidate in
            let depth = infos[lines[candidate]].stackDepth
            return ((lines[candidate] + 1)...line).allSatisfy { infos[$0].matched >= depth }
        }
    }
}

private func listTaskLines(_ text: String) -> [Int] { TaskItem.parseAll(in: text).map(\.lineNumber) }

private func expectSameTasks(_ text: String, _ name: String) {
    let editor = editorTaskLines(text)
    let list = listTaskLines(text)
    let context = "\(name) in \(text.debugDescription.prefix(200))"
    #expect(editor == list, "\(name): editor \(editor), list \(list) in \(text.debugDescription.prefix(200))")
    // The same tasks sit in the same list items (a subtask of the editor is a subtask in the list).
    let editorStructure = editorParents(text)
    let listStructure = TaskItem.parseAll(in: text).map(\.parentIndex)
    if editor == list {
        #expect(
            editorStructure == listStructure, "\(context): parents editor \(editorStructure), list \(listStructure)")
    }
}

/// Tasks and labels both: every variant of a text is checked for the two.
private func expectSame(_ text: String, _ name: String) {
    expectSameTasks(text, name)
    expectSameLabels(text, name)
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
    #expect(examples.count >= 716)  // Fixtures only grow; a lower count means a file failed to load.
    for (name, text) in examples {
        expectSame(text, name)
        // The same after a frontmatter (closed with `---` or `...`), and as the content of one that is never closed.
        for closing in ["---", "..."] {
            let note = "---\ntemplate: |\n  - [ ] a\n\(closing)\n" + text
            expectSame(note, name + " (frontmatter \(closing))")
        }
        expectSame("---\n" + text, name + " (unclosed frontmatter)")
        expectSame("> " + text.replacingOccurrences(of: "\n", with: "\n> ") + "\n", name + " (quoted)")
        expectSame("- [ ] a\n" + text, name + " (after a task)")
        // A task in front of, after and inside what the example opens (a list, a quote, a block that is still open).
        expectSame("- [ ] before\n\n" + text, name + " (after a task)")
        expectSame(text + "\n- [ ] after #t\n", name + " (task after)")
        expectSame(text + "\n\n- [x] after\n- [ ] more\n", name + " (tasks after a blank line)")
        expectSame("> " + text.replacingOccurrences(of: "\n", with: "\n> ") + "\n- [ ] out\n", name + " (quoted)")
        // Only the first line has a marker: the lines after it are lazy continuation lines or end the container.
        expectSame("> " + text + "\n- [ ] out\n  - [ ] sub\n", name + " (lazy quote)")
        expectSame("- [ ] a\n" + text + "\n  - [ ] sub\n", name + " (lazy item)")
        expectSame("- a\n" + text + "\n- [ ] out\n    - [ ] deep\n", name + " (lazy item without a task)")
        // Numbers other than 1, `)` and a task right after the text.
        expectSame(text + "\n2. [ ] two\n1) [ ] one\n   - [ ] sub\n", name + " (numbered)")
        expectSame("> " + text + "\n2) [ ] two\n> 3. [ ] three\n", name + " (numbered after a quote)")
    }
}

/// A definition may take up to three lines: `[label]:`, the destination, the title. What the lines after it are
/// (a paragraph, a list item, a task) must not depend on which scanner reads them.
private let definitionLineTexts = [
    "[a]:\n/u\n- [ ] x [a]\n",
    "[a]:\n  /u\n  'title'\n2. [ ] t [a]\n",
    "[a]: /u\n'title'\n2. [ ] t\n",
    "[a]: /u\n\"t\" x\n2. [ ] t\n",
    "| h | i |\n| - | - |\n- [a]:\n  /u\n- [ ] x [a]\n",
    "| h | i |\n| - | - |\n> [a]:\n> /u\n> - [ ] x [a]\n",
    "| h | i |\n| - | - |\n| c | d |\n[a]:\n/u\n- [ ] x [a]\n",
    "[a]: /u \"t\"\n\"more\"\n2. [ ] t\n",
    "[a]:\n/u \"t\"\n\"more\"\n2. [ ] t\n",
    "[a]:\n/u\n'one'\n'two'\n2. [ ] t\n",
    "- [ ] a\n  [b]:\n  /u\n  - [ ] c [b]\n",
    "- [ ] a\n  [b]:\n  /u\n  (t)\n  - [ ] c [b]\n",
    "- [b]:\n  /u\n  - [ ] c [b]\n",
    "> [a]:\n> /u\n> (t)\n> - [ ] q [a]\n",
    "> [a]:\n/u\n2. [ ] b\n",
    "> [a]: /u\n'title'\n2. [ ] b\n",
    "[a]:\n---\n2. [ ] x\n",
    "[a]:\n===\n2. [ ] x\n",
    "[a]:\n- /u\n- [ ] x\n",
    "[a]:\n2. \"t\"\n- [ ] x\n",
    "[a]:\n1. \"t\"\n- [ ] x\n",
    "[a]:\n-\n- [ ] x\n",
    "[a]:\n$$\n- [ ] x\n$$\n- [ ] y\n",
    "[a]:\n```\n- [ ] x\n```\n- [ ] y\n",
    "[a]:\n/u %% c\n- [ ] x\n%%\n- [ ] y\n",
    "[a]:\n[[Note]]\n- [ ] x [a]\n",
    "[a]:\n![[img.png]]\n- [ ] x\n",
    "[a]:\n\n/u\n- [ ] x\n",
    "[a]:\n/u\n    \"code?\"\n    - [ ] x\n",
    "[a]:\n        /u\n        \"t\"\n2. [ ] x\n",
    "[a]:\n# h\n- [ ] x\n",
    "[a]:\n[^1]: note\n2. [ ] x\n",
    "[a]:\n    [^1]: note\n2. [ ] x\n",
    "[a]:\n${toc}\n2. [ ] x\n",
    "text\n[a]:\n/u\n2. [ ] x\n",
    "- [ ] a\n[b]:\n/u\n2. [ ] x [b]\n",
    "- [ ] a\n  [b]:\nlazy\n  - [ ] x\n",
    "[a]:\n| h | i |\n| - | - |\n- [ ] x\n",
    "| h | i |\n[a]:\n/u\n| - | - |\n- [ ] x\n",
    "- [x]:\n  /u\n- [ ]:\n  /u\n  - [ ] x\n",
    "[^1]:\n/u\n2. [ ] x\n",
    "[a]: /u\n\n\"t\"\n2. [ ] x\n",
    "[a]:\n/u\n\n'title'\n2. [ ] x [a]\n",
]

@Test func definitionsOverLinesHaveTheSameTasksAndLabelsInEditorAndList() {
    for (index, text) in definitionLineTexts.enumerated() {
        expectSame(text, "definition lines \(index)")
        expectSame("> " + text.replacingOccurrences(of: "\n", with: "\n> "), "definition lines \(index) (quoted)")
        expectSame("- " + text.replacingOccurrences(of: "\n", with: "\n  "), "definition lines \(index) (in an item)")
        expectSame("---\na: |\n  - [ ] f\n---\n" + text, "definition lines \(index) (after a frontmatter)")
        expectSame("---\n" + text, "definition lines \(index) (unclosed frontmatter)")
    }
    let labels = definitionLineTexts.map { MarkdownTokenizer($0).definedLinkLabels }
    // The first ones are definitions of `a`, the one with a `[[Note]]` is not.
    #expect(labels[0] == ["a"])
    #expect(labels[1] == ["a"])
    let wiki = definitionLineTexts.firstIndex { $0.hasPrefix("[a]:\n[[Note]]") }
    #expect(wiki.map { labels[$0].isEmpty } == true)
    #expect(TaskItem.parseAllWithLabels(in: definitionLineTexts[1]).labels == ["a"])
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
        // A thematic break and a setext underline end the paragraph, so a numbered item may start a list again.
        "Text\n\n***\n2. [ ] a\n",
        "Nadpis\n=====\n2. [ ] a\n",
        "x\n\n---\n3. [ ] a\n",
        "- [ ] a\n  ***\nx\n    - [ ] b\n",
        "- [ ] a\n  ***\nx\n  - [ ] b\n",
        "- [ ] a\n  ---\nlazy\n  - [ ] b\n* * *\n2. [ ] c\n",
        // A table is no paragraph a line can continue lazily.
        "- [ ] a\n  | h | i |\n  | - | - |\nx\n    - [ ] b\n",
        "- [ ] a\n  | h | i |\n  | - | - |\nx\n  - [ ] b\n",
        "> | h | i |\n> | - | - |\n> | 1 | 2 |\nx\n    - [ ] b\n",
        "> a | b\n| - | - |\n  - [ ] c\n",
        "- a | b\n  | - | - |\n  | 1 | 2 |\nx\n  - [ ] c\n",
        "- [ ] a\n  | h |\n  | - | - |\nx\n  - [ ] b\n",
        "${toc}\n---\n2. [ ] a\n[^1]: n\n---\n3. [ ] b\n",
    ]
    for (index, text) in edges.enumerated() {
        expectSameTasks(text, "edge \(index)")
        expectSameLabels(text, "edge \(index)")
    }
}

/// A frontmatter is no content for the editor, so a task in it (a YAML block scalar with a template) is no task in the
/// list either, and the line numbers of the tasks after it stay the same.
@Test func frontmatterHasTheSameTasksInEditorAndList() {
    let edges = [
        "---\ntemplate: |\n  - [ ] daily review\n---\n- [ ] a\n  - [ ] b\n",
        "---\ntitle: x\n...\n2. [ ] a\n",
        "---\n---\n- [ ] a\n",
        "...\n- [ ] a\n",
        "---\n- [ ] a\n",
        "---\n- [ ] a\n- [ ] b\n...\n- [ ] c\n",
        "\u{FEFF}---\n- [ ] a\n---\n- [ ] b\n",
        "---\r\n- [ ] a\r\n---\r\n- [ ] b\r\n",
        "---\r- [ ] a\r---\r- [ ] b\r",
        "\n---\n- [ ] a\n---\n- [ ] b\n",
        " ---\n- [ ] a\n---\n- [ ] b\n",
        "----\n- [ ] a\n---\n- [ ] b\n",
        "--- \n- [ ] a\n...\t\n- [ ] b\n",
        "--- x\n- [ ] a\n---\n- [ ] b\n",
        "---\n- [ ] a\n----\n- [ ] b\n---\n- [ ] c\n",
        "---\n- [ ] a\n---\n---\n- [ ] b\n---\n- [ ] c\n",
        "---\n- [ ] a\n---\nText\n---\n2. [ ] b\n",
        "---\n%% open\n---\n- [ ] a\n%%\n- [ ] b\n",
        "---\n$$\n---\n- [ ] a\n$$\n- [ ] b\n",
        "---\n```\n---\n- [ ] a\n```\n- [ ] b\n",
        "---\n> - [ ] a\n---\n> - [ ] b\n",
        "---\n[a]: /u\n---\n- [ ] [a]\n",
        "---\ntitle: x\n---\n- [ ] a\n  continues\n    - [ ] b\n",
        "- [ ] a\n---\n- [ ] b\n---\n",
        "---\n---\n---\n- [ ] a\n",
        "---\n...\n- [ ] a\n",
    ]
    for (index, text) in edges.enumerated() {
        expectSameTasks(text, "frontmatter \(index)")
        expectSameLabels(text, "frontmatter \(index)")
    }
    let skipped = TaskItem.parseAll(in: "---\ntemplate: |\n  - [ ] daily review\n---\n- [ ] a\n")
    #expect(skipped.map(\.lineNumber) == [4])
}

/// The two read a few lines the same way that used to differ: `${toc}` and a footnote that is indented by 4 or more
/// spaces (a continuation of the paragraph), and definitions that are not on the first level of a list.
@Test func indentedTocFootnotesAndNestedDefinitionsAreTheSameInEditorAndList() {
    let edges = [
        "a\n    ${toc}\n---\n2. [ ] b\n",
        "a\n    ${toc}\n===\n2. [ ] b\n",
        "a\n      [^1]: note\n---\n2. [ ] b\n",
        "a\n    [^1]: x | y\n    | - | - |\n- [ ] b\n",
        "- [ ] a\n    ${toc}\n    | h | i |\n    | - | - |\nx\n    - [ ] b\n",
        "- [ ] a\n    [^1]: note\n  | h | i |\n  | - | - |\n- [ ] b\n",
        "> a\n>     [^1]: note\n> ---\n2. [ ] b\n",
        "- - [^1]: a | b\n    | - | - |\n    x\n  - [ ] c\n",
        "- - [^1]: a\n    ---\n  - [ ] c\n",
        "- - [a]: /u\n  - [ ] c [a]\n",
        "- [a]: /u\n  - [ ] c [a]\n",
        "- - - [^1]: a\n    - [ ] c\n",
        "- ${toc}\n  ---\n  2. [ ] c\n",
        "- - [^1]: a | b\n  | - | - |\n- [ ] c\n",
    ]
    for (index, text) in edges.enumerated() {
        expectSameTasks(text, "indented \(index)")
        expectSameLabels(text, "indented \(index)")
    }
}

/// The marker of a callout, `[!name]{…}`, is no text. Both scanners must read a `%%` or a backtick in its braces the
/// same way, and only on the line that opens the callout: on the line of a quote that goes on it is text.
@Test func calloutMarkersHaveTheSameCommentsInEditorAndList() {
    // text and the last task that stays visible
    let cases: [(String, String)] = [
        ("> [!tip]{.red %%}\n> - [ ] Visible\n> %%\n", "Visible"),
        ("> text\n> [!tip]{.red %%}\n> - [ ] hidden\n> %%\n> - [ ] shown\n", "shown"),
        ("> [!tip]{`} %% hidden`\n> - [ ] hidden\n> %%\n> - [ ] shown\n", "shown"),
        ("> [!tip]{.red} T %%\n> - [ ] hidden\n> %%\n> - [ ] shown\n", "shown"),
        ("> [!tip]{.red %%}x\n> - [ ] hidden\n> %%\n> - [ ] shown\n", "shown"),
        ("> > [!tip]{%%}\n> > - [ ] Nested\n", "Nested"),
        ("> [!a]\n> > [!tip]{%%}\n> > - [ ] Nested\n", "Nested"),
        ("> a\n> > [!tip]{%%}\n> > - [ ] Nested\n> > %%\n> > - [ ] shown\n", "shown"),
        ("- > [!tip]{.red %%}\n  > - [ ] In item\n", "In item"),
        ("1. > [!a]{%%}\n2. > [!b]{%%}\n   > - [ ] Two\n", "Two"),
        ("- > a\n  > [!tip]{%%}\n  > - [ ] hidden\n  > %%\n  > - [ ] shown\n", "shown"),
        ("> [!tip]{.red `}\n> - [ ] Visible `code`\n", "Visible `code`"),
        ("> [!tip]{.red}+ title `a`\n> - [ ] Visible\n", "Visible"),
    ]
    for (text, visible) in cases {
        expectSame(text, text)
        #expect(TaskItem.parseAll(in: text).map(\.text).last == visible, "\(text.debugDescription)")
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
        "[a]:\n/u\n[b]:\n  <c d>\n  'x'\n[c]: /u\n\"t\"\n[d]:\n/u \"t\" x\n[e]:\n\n/u\n",
        "> [a]:\n> /u\n> [b]:\n/u\n- [x]:\n  /u\n[^f]:\n/u\n",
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

import Foundation
import Testing

@testable import MarkdownKit

private func frontmatter(_ text: String) -> Frontmatter? { MarkdownDocument(text).frontmatter }

@Test func frontmatterTypedValues() throws {
    let text = """
        ---
        title: Plný název
        text: hello
        number: 42
        float: 1.5
        flag: true
        off: false
        empty:
        nothing: null
        created: 2026-11-02
        stamp: 2026-11-02T09:30:00Z
        quoted: "42"
        list: [a, 2, true]
        map:
          nested: value
          seznam:
            - jedna
            - dva
        ---
        body
        """
    let note = try #require(frontmatter(text))
    #expect(note.error == nil)
    #expect(note["text"] == .string("hello"))
    #expect(note["number"] == .integer(42))
    #expect(note["float"] == .double(1.5))
    #expect(note["flag"] == .bool(true), "\(String(describing: note["flag"]))")
    #expect(note["off"] == .bool(false))
    #expect(note["empty"] == .null && note["nothing"] == .null)
    #expect(note["quoted"] == .string("42"))
    #expect(note["list"] == .list([.string("a"), .integer(2), .bool(true)]))
    let seznam: FrontmatterValue = .list([.string("jedna"), .string("dva")])
    let nested: [String: FrontmatterValue] = ["nested": .string("value"), "seznam": seznam]
    #expect(note["map"] == FrontmatterValue.map(nested))
    guard case .date(let date, let source) = try #require(note["created"]) else {
        Issue.record("created is not a date")
        return
    }
    #expect(source == "2026-11-02")
    #expect(date.timeIntervalSince1970 == 1_793_577_600)
    if case .date(let stamp, _) = try #require(note["stamp"]) {
        #expect(stamp.timeIntervalSince1970 == 1_793_611_800)
    } else {
        Issue.record("stamp is not a date")
    }
    // Keys keep the order of the file and know their line.
    #expect(note.entries.map(\.key).prefix(4) == ["title", "text", "number", "float"])
    #expect(note.entries.first?.line == 1)
    #expect(note.entries.first { $0.key == "map" }?.line == 13)
    #expect(note.title == "Plný název")
}

@Test func frontmatterKnownFields() throws {
    let text = """
        ---
        title: 2026
        tags: [kolo, "#servis", oblast/dilna, 2026, Zahrada]
        aliases: [Note 62, "Alias: s dvojtečkou"]
        cssclasses: [siroka, ukazka]
        ---
        """
    let note = try #require(frontmatter(text))
    #expect(note.title == "2026")
    #expect(note.tags == ["kolo", "servis", "oblast/dilna", "Zahrada"])
    #expect(note.aliases == ["Note 62", "Alias: s dvojtečkou"])
    #expect(note.cssClasses == ["siroka", "ukazka"])

    // `tags` and `aliases` as a plain string, `cssclasses` separated by spaces.
    let plain = try #require(
        frontmatter("---\ntags: 'kolo, servis #tretí'\naliases: Jedno jméno\ncssclasses: a b\n---\n"))
    #expect(plain.tags == ["kolo", "servis", "tretí"])
    #expect(plain.aliases == ["Jedno jméno"])
    #expect(plain.cssClasses == ["a", "b"])

    // Tags are normalized to NFC.
    let decomposed = try #require(frontmatter("---\ntags: [ud\u{0072}\u{0301}zba]\n---\n"))
    #expect(decomposed.tags == ["ud\u{0155}zba"])

    // A missing or empty field.
    let empty = try #require(frontmatter("---\ntags:\naliases: []\ntitle: ''\n---\n"))
    #expect(empty.tags.isEmpty && empty.aliases.isEmpty && empty.title == nil && empty.cssClasses.isEmpty)
}

@Test func frontmatterLocation() throws {
    let note = try #require(frontmatter("---\na: 1\n---\n# H\n"))
    #expect(note.location.range == 0..<13)
    #expect(note.location.lines == 0...2)
    #expect(note.yaml == "a: 1\n" && note.yamlStartLine == 1)
    // An empty frontmatter.
    let blank = try #require(frontmatter("---\n---\nx"))
    #expect(blank.entries.isEmpty && blank.error == nil && blank.yaml.isEmpty)
    // `...` closes it too, spaces after the delimiters are allowed, a missing final line break is too.
    #expect(frontmatter("---  \na: 1\n...") != nil)
}

@Test func documentFrontmatterOnlyAtTheStart() {
    #expect(frontmatter("\n---\na: 1\n---\n") == nil)
    #expect(frontmatter(" ---\na: 1\n---\n") == nil)
    #expect(frontmatter("text\n---\na: 1\n---\n") == nil)
    // An unclosed frontmatter is plain text: no frontmatter, the body is parsed.
    let unclosed = MarkdownDocument("---\ntags: [a]\n# Nadpis #tag\n")
    #expect(unclosed.frontmatter == nil)
    #expect(unclosed.headings.map(\.text) == ["Nadpis #tag"])
    // A thematic break later is not a frontmatter.
    #expect(frontmatter("# H\n\n---\na: 1\n---\n") == nil)
}

@Test func frontmatterWithBOMAndLineEndings() throws {
    for ending in ["\n", "\r\n", "\r"] {
        let text = ["---", "title: Název", "tags: [a]", "---", "# H"].joined(separator: ending) + ending
        let note = try #require(frontmatter(text), "\(ending.debugDescription)")
        #expect(note.title == "Název" && note.tags == ["a"] && note.error == nil)
        let withBOM = try #require(frontmatter("\u{FEFF}" + text))
        #expect(withBOM.title == "Název" && withBOM.error == nil)
        #expect(withBOM.location.range.lowerBound == 0)
    }
}

@Test func invalidFrontmatterIsAnErrorWithPosition() throws {
    let text = "---\ntags: [kolo, servis\naliases: : nesmysl\n---\n\n# Nadpis #tag-z-tela\n"
    let document = MarkdownDocument(text)
    let note = try #require(document.frontmatter)
    let error = try #require(note.error)
    #expect(note.entries.isEmpty && note.tags.isEmpty && note.title == nil)
    #expect(!error.message.isEmpty)
    #expect(error.line >= 1 && error.line <= 3)
    #expect(error.offset == document.lineRange(error.line).lowerBound + error.column)
    // The body is still parsed.
    #expect(document.headings.map(\.text) == ["Nadpis #tag-z-tela"])
    #expect(document.tags.map(\.name) == ["tag-z-tela"])
}

@Test func errorColumnsAreUTF16() throws {
    // The error is after an emoji (two UTF-16 units, one scalar).
    let text = "---\nkey: \"😀 a\" b\n---\n"
    let note = try #require(frontmatter(text))
    let error = try #require(note.error)
    #expect(error.line == 1)
    let lineLength = "key: \"😀 a\" b".utf16.count
    #expect(error.column > 8 && error.column <= lineLength)
}

@Test func frontmatterThatIsNotAMapping() throws {
    for yaml in ["- a\n- b", "just text", "[a, b]", "42"] {
        let note = try #require(frontmatter("---\n\(yaml)\n---\n"), "\(yaml)")
        #expect(note.error != nil && note.entries.isEmpty, "\(yaml)")
    }
    // A comment only is an empty frontmatter.
    let comment = try #require(frontmatter("---\n# jen komentář\n---\n"))
    #expect(comment.error == nil && comment.entries.isEmpty)
}

@Test func duplicateKeysAndTabsAreErrors() throws {
    let duplicate = try #require(frontmatter("---\na: 1\nb: 2\na: 3\n---\n"))
    #expect(duplicate.error != nil)
    let tab = try #require(frontmatter("---\nmap:\n\tkey: 1\n---\n"))
    #expect(tab.error != nil)
}

@Test func yamlAliasesAreResolvedAndBounded() throws {
    let ok = try #require(frontmatter("---\nbase: &b [x, y]\ncopy: *b\n---\n"))
    #expect(ok["copy"] == .list([.string("x"), .string("y")]))
    let unknown = try #require(frontmatter("---\ncopy: *nowhere\n---\n"))
    #expect(unknown.error != nil)
    // A small text that expands to a huge tree (billion laughs) is refused, not expanded.
    var bomb = "---\na: &a [x, x, x, x, x, x, x, x, x, x]\n"
    var previous = "a"
    for name in ["b", "c", "d", "e", "f", "g", "h", "i", "j"] {
        bomb += "\(name): &\(name) [" + Array(repeating: "*\(previous)", count: 10).joined(separator: ", ") + "]\n"
        previous = name
    }
    bomb += "---\n"
    let note = try #require(frontmatter(bomb))
    #expect(note.error != nil && note.entries.isEmpty)
}

@Test func deepAndHugeFrontmatterDoesNotCrash() throws {
    let deep = try #require(frontmatter("---\na: " + String(repeating: "[", count: 100_000) + "\n---\n"))
    #expect(deep.error != nil)
    let nested = try #require(
        frontmatter("---\na: " + String(repeating: "[", count: 200) + String(repeating: "]", count: 200) + "\n---\n"))
    #expect(nested.error != nil)
    var block = "---\n"
    for level in 0..<2_000 { block += String(repeating: " ", count: level) + "k\(level):\n" }
    block += "---\n"
    #expect(frontmatter(block)?.error != nil)
    let huge = try #require(frontmatter("---\na: " + String(repeating: "x", count: 600_000) + "\n---\n"))
    #expect(huge.error != nil)
    // Quoted brackets are not nesting.
    let quoted = try #require(frontmatter("---\na: \"" + String(repeating: "[", count: 1_000) + "\"\n---\n"))
    #expect(quoted.error == nil)
}

@Test func frontmatterKeysThatAreNotStrings() throws {
    let note = try #require(frontmatter("---\n1: one\ntrue: yes\n? [a, b]\n: complex\nplain: x\n---\n"))
    #expect(note.error == nil)
    #expect(note["1"] == .string("one") && note["plain"] == .string("x"))
    #expect(note["true"] != nil)
    #expect(note.entries.count == 3)
}

@Test func frontmatterEntriesKnowTheStyleOfTheirScalar() throws {
    let text =
        "---\na: plain\nb: \"q\"\nc: 'q'\nd: !!str \"t\"\ne: |\n  x\nf:\n  >\n  y\n"
        + "g:\n  - 1\nh: [1]\ni: {k: v}\nj:\n---\n"
    let entries = try #require(frontmatter(text)?.entries)
    let styles = Dictionary(uniqueKeysWithValues: entries.map { ($0.key, $0.scalarStyle) })
    #expect(styles["a"] == .some(.plain) && styles["j"] == .some(.plain))
    #expect(styles["b"] == .some(.quoted) && styles["c"] == .some(.quoted) && styles["d"] == .some(.quoted))
    #expect(styles["e"] == .some(.block) && styles["f"] == .some(.block))
    #expect(styles["g"] == .some(nil) && styles["h"] == .some(nil) && styles["i"] == .some(nil))
}

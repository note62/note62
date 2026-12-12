import Foundation
import Testing

@testable import MarkdownKit

/// What the tokenizer says must be what the model says (docs/02: one block logic for the editor and the index),
/// and the positions of the model must be consistent with its own line functions.
func checkConsistency(_ text: String, _ name: String = "") {
    let document = MarkdownDocument(text)
    checkAgreement(document, name)
    checkPositions(document, name)
}

private func checkAgreement(_ document: MarkdownDocument, _ name: String) {
    let text = document.text
    let tokens = MarkdownTokenizer(text).tokens
    let length = text.utf16.count
    func ranges(_ matches: (TokenKind) -> Bool) -> [Range<Int>] { tokens.filter { matches($0.kind) }.map(\.range) }

    // What is a link, a tag, a block ID, a heading or a task for the editor is one in the model.
    let linkKinds: [TokenKind] = [.wikilink, .embed, .link, .image]
    // A reference definition is a link of the model too (one for a label, not for a footnote, #222): it starts where
    // the `linkDefinition` token starts; the other links are the link tokens.
    let definitionStarts = Set(
        tokens.filter { $0.kind == .linkDefinition && !document.substring($0.range).hasPrefix("[^") }.map(
            \.range.lowerBound))
    let definitionLinks = document.links.filter { definitionStarts.contains($0.location.range.lowerBound) }
    #expect(
        document.links.filter { !definitionStarts.contains($0.location.range.lowerBound) }.map(\.location.range)
            == ranges { linkKinds.contains($0) }, "\(name): links")
    #expect(definitionLinks.count <= definitionStarts.count, "\(name): definitions")
    // Every link that is not made of a link token starts on a `linkDefinition` token.
    let linkTokenStarts = Set(ranges { linkKinds.contains($0) }.map(\.lowerBound))
    for link in document.links where !linkTokenStarts.contains(link.location.range.lowerBound) {
        #expect(definitionStarts.contains(link.location.range.lowerBound), "\(name): link without a token")
    }
    #expect(document.tags.map(\.location.range) == ranges { $0 == .tag }, "\(name): tags")
    #expect(document.blockIDs.map(\.location.range) == ranges { $0 == .blockID }, "\(name): block IDs")
    #expect(document.callouts.count == ranges { $0 == .calloutMarker }.count, "\(name): callouts")
    // A heading of the model spans the lines of its paragraph (setext), the token is on the last one.
    let headingTokens = tokens.filter { if case .heading = $0.kind { true } else { false } }
    #expect(document.headings.count == headingTokens.count, "\(name): headings")
    for (heading, token) in zip(document.headings, headingTokens) {
        #expect(heading.location.range.contains(token.range.lowerBound), "\(name): heading position")
    }
    #expect(
        document.taskLines.map(\.checkboxRange)
            == tokens.filter { if case .taskCheckbox = $0.kind { true } else { false } }.map(\.range),
        "\(name): tasks")
    #expect(document.tokens == tokens, "\(name): tokens")
    // The kinds agree with the first characters of the link.
    for link in document.links where !definitionStarts.contains(link.location.range.lowerBound) {
        let piece = document.substring(link.location.range)
        switch link.kind {
        case .wikilink: #expect(piece.hasPrefix("[["), "\(name): \(piece)")
        case .embed: #expect(piece.hasPrefix("![["), "\(name): \(piece)")
        // The text of a link may start with a bracket (`[[a] b](c)`), a wikilink has no `(`.
        case .markdown:
            #expect(piece.hasPrefix("[") && (!piece.hasPrefix("[[") || piece.hasSuffix(")")), "\(name): \(piece)")
        case .image: #expect(piece.hasPrefix("!["), "\(name): \(piece)")
        }
    }

    // Comments cover every comment token, code blocks every fence.
    let commentTokens = ranges { $0 == .comment }
    for token in commentTokens {
        #expect(document.comments.contains { $0.location.range.contains(token.lowerBound) }, "\(name): comment")
    }

}

private func checkPositions(_ document: MarkdownDocument, _ name: String) {
    let length = document.utf16Count
    // Positions: inside the text, lines and columns agree with `line(at:)`, elements are in order.
    var locations: [(String, SourceSpan)] = []
    locations += document.headings.map { ("heading", $0.location) }
    locations += document.links.map { ("link", $0.location) }
    locations += document.tags.map { ("tag", $0.location) }
    locations += document.blockIDs.map { ("blockID", $0.location) }
    locations += document.callouts.map { ("callout", $0.location) }
    locations += document.comments.map { ("comment", $0.location) }
    locations += document.codeBlocks.map { ("code", $0.location) }
    locations += document.taskLines.map { ("task", $0.location) }
    if let frontmatter = document.frontmatter { locations.append(("frontmatter", frontmatter.location)) }
    for (kind, location) in locations {
        #expect(location.range.lowerBound >= 0 && location.range.upperBound <= length, "\(name): \(kind) bounds")
        #expect(
            location.lines.lowerBound == document.line(at: location.range.lowerBound), "\(name): \(kind) first line")
        #expect(
            location.column == location.range.lowerBound - document.lineRange(location.lines.lowerBound).lowerBound,
            "\(name): \(kind) column")
        #expect(
            location.range.isEmpty
                || location.lines.upperBound == document.line(at: location.range.upperBound - 1),
            "\(name): \(kind) last line")
    }
    for pair in [document.links.map(\.location.range), document.tags.map(\.location.range)] {
        #expect(zip(pair, pair.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound }, "\(name): order")
    }
    for link in document.links {
        for inner in [link.targetRange, link.textRange].compactMap({ $0 }) {
            #expect(
                inner.lowerBound >= link.location.range.lowerBound
                    && inner.upperBound <= link.location.range.upperBound,
                "\(name): inner range")
        }
    }
    for heading in document.headings {
        #expect(heading.textRange.lowerBound >= heading.location.range.lowerBound, "\(name): heading text")
        #expect(heading.textRange.upperBound <= heading.location.range.upperBound, "\(name): heading text")
        #expect(!heading.text.hasPrefix(" ") && !heading.text.hasSuffix(" "), "\(name): heading text trimmed")
    }
    for block in document.blockIDs {
        #expect(block.blockLines.upperBound == block.location.lines.lowerBound, "\(name): block lines")
        #expect(block.blockLines.lowerBound <= block.blockLines.upperBound, "\(name): block lines")
    }
    for block in document.codeBlocks {
        if let content = block.contentRange {
            #expect(content.lowerBound >= block.location.range.lowerBound - 4, "\(name): code content")
            #expect(content.upperBound <= length, "\(name): code content")
        }
    }
    if let frontmatter = document.frontmatter, let error = frontmatter.error {
        #expect(error.line >= 1 && error.line <= frontmatter.location.lines.upperBound, "\(name): error line")
        #expect(error.offset == document.lineRange(error.line).lowerBound + error.column, "\(name): error offset")
    }
}

private let vaultRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/SampleVault")

func vaultNotesForDocument() -> [(name: String, text: String)] {
    guard let walker = FileManager.default.enumerator(at: vaultRoot, includingPropertiesForKeys: nil) else { return [] }
    var notes: [(String, String)] = []
    for case let url as URL in walker where url.pathExtension == "md" {
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            notes.append((String(url.path.dropFirst(vaultRoot.path.count + 1)), text))
        }
    }
    return notes.sorted { $0.0 < $1.0 }
}

@Test func everySampleNoteIsConsistentWithTheTokenizer() {
    let notes = vaultNotesForDocument()
    #expect(notes.count > 20)
    for (name, text) in notes { checkConsistency(text, name) }
}

@Test func everySampleNoteGivesTheSameElementsWithAnyLineEnding() {
    for (name, text) in vaultNotesForDocument() where !text.utf16.contains(0x0D) {
        let reference = MarkdownDocument(text)
        for ending in ["\r\n", "\r"] {
            let converted = MarkdownDocument(text.replacingOccurrences(of: "\n", with: ending))
            #expect(converted.links.map(\.target) == reference.links.map(\.target), "\(name)")
            #expect(converted.links.map(\.heading) == reference.links.map(\.heading), "\(name)")
            #expect(converted.links.map(\.location.line) == reference.links.map(\.location.line), "\(name)")
            #expect(converted.tags.map(\.name) == reference.tags.map(\.name), "\(name)")
            #expect(converted.headings.map(\.text) == reference.headings.map(\.text), "\(name)")
            #expect(converted.blockIDs.map(\.id) == reference.blockIDs.map(\.id), "\(name)")
            #expect(converted.callouts.map(\.type) == reference.callouts.map(\.type), "\(name)")
            #expect(converted.callouts.map(\.location.lines) == reference.callouts.map(\.location.lines), "\(name)")
            #expect(converted.comments.map(\.text) == reference.comments.map(\.text), "\(name)")
            #expect(converted.codeBlocks.map(\.content) == reference.codeBlocks.map(\.content), "\(name)")
            #expect(converted.taskLines.map(\.location.line) == reference.taskLines.map(\.location.line), "\(name)")
            #expect(converted.frontmatter?.entries == reference.frontmatter?.entries, "\(name)")
            #expect(converted.frontmatter?.error?.line == reference.frontmatter?.error?.line, "\(name)")
        }
    }
}

@Test func randomTextsAreConsistent() {
    var rng = SplitMix64(state: 18)
    for round in 0..<600 {
        let text = randomText(&rng, count: Int.random(in: 1...40, using: &rng))
        checkConsistency(text, "round \(round): \(text.debugDescription)")
    }
}

@Test func structuredRandomTextsAreConsistent() {
    // Texts built from the elements of the format: more links, tags and blocks than random snippets give.
    let parts: [String] = [
        "[[Note]]", "[[Note#H]]", "[[Note#^id]]", "[[A|b]]", "![[a.png|300]]", "![[a.pdf#page=2]]", "[t](a.md)",
        "[t](<a b.md> \"t\")", "![i](a.png)", "#tag", "#a/b", "#ff0000", "`code [[A]]`", "%% hidden %%", "%%", "^id",
        "> ",
        "> [!tip]- ", "- [ ] ", "- ", "1. ", "# ", "## ", "```tasks\n", "```\n", "~~~\n", "\n", "\n", "\r\n", " ",
        "text ",
        "|", "\\", "[", "]", "(", ")", "<", ">", "😀", "e\u{301}", "---\n", "title: x\n", "tags: [a]\n",
    ]
    var rng = SplitMix64(state: 1803)
    for round in 0..<600 {
        var text = ""
        for _ in 0..<Int.random(in: 1...30, using: &rng) { text += parts.randomElement(using: &rng) ?? "" }
        checkConsistency(text, "round \(round): \(text.debugDescription)")
    }
}

@Test func nastyInputsDoNotCrash() {
    let nasty: [String] = [
        "", "\n", "\r", "\r\n", "\u{FEFF}", "\u{FEFF}---\n---", "---", "---\n", "---\n---", "...", "%%", "%%%%%%", "[[",
        "]]",
        "[[[[[[[[", "![[", "![", "[](", "[]()", "[](<", "[](<>", "[a](<b", "[a](b \"c", "[a](b 'c)", "[a](b (c)",
        String(repeating: "[", count: 5_000),
        String(repeating: "[[", count: 3_000) + "x" + String(repeating: "]]", count: 3_000),
        String(repeating: "[a](", count: 3_000), String(repeating: "`", count: 5_000),
        String(repeating: "%%", count: 5_000),
        String(repeating: "> ", count: 3_000) + "[!note] x", String(repeating: "- ", count: 3_000) + "[ ] x",
        String(repeating: "```\n", count: 2_000), String(repeating: "#", count: 10_000),
        "#" + String(repeating: "a/", count: 5_000),
        "> [!" + String(repeating: "a", count: 10_000) + "]",
        "text ^" + String(repeating: "a", count: 10_000), "😀", String(repeating: "\u{0301}", count: 1_000),
        "---\n" + String(repeating: "a: [", count: 1_000) + "\n---\n",
        "![[" + String(repeating: "a|", count: 5_000) + "]]", "[[" + String(repeating: "#", count: 5_000) + "]]",
        "[x](" + String(repeating: "(", count: 5_000) + ")", "\0\0\0 [[\0]]",
    ]
    for text in nasty { checkConsistency(text, "\(text.prefix(40).debugDescription)") }
}

@Test func linearOnLargeInput() {
    // Many elements of every kind: the model has to stay linear (no quadratic search for fences or lines).
    var text = "---\ntitle: x\ntags: [a]\n---\n"
    for i in 0..<4_000 {
        text +=
            "# Nadpis \(i)\n\n- [ ] úkol \(i) #tag\(i) [[Note \(i)#H]] [t](a\(i).md) ^id\(i)\n\n```tasks\nview: today\n```\n"
        text += "> [!tip] T\n> body %% c %%\n\n"
    }
    let started = Date()
    let document = MarkdownDocument(text)
    #expect(document.headings.count == 4_000 && document.links.count == 8_000 && document.codeBlocks.count == 4_000)
    #expect(document.callouts.count == 4_000 && document.comments.count == 4_000 && document.blockIDs.count == 4_000)
    #expect(Date().timeIntervalSince(started) < 10)
}

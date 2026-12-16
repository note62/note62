import Foundation
import Testing

@testable import MarkdownKit

private let vaultRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/SampleVault")

private func vaultNotes() -> [(name: String, text: String)] {
    guard let walker = FileManager.default.enumerator(at: vaultRoot, includingPropertiesForKeys: nil) else { return [] }
    var notes: [(String, String)] = []
    for case let url as URL in walker where url.pathExtension == "md" {
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            notes.append((String(url.path.dropFirst(vaultRoot.path.count + 1)), text))
        }
    }
    return notes.sorted { $0.0 < $1.0 }
}

private func note(_ name: String) throws -> String {
    try String(contentsOf: vaultRoot.appendingPathComponent(name), encoding: .utf8)
}

@Test func everySampleNoteTokenizesConsistently() {
    let notes = vaultNotes()
    #expect(notes.count > 20)
    for (name, text) in notes {
        let tokenizer = MarkdownTokenizer(text)
        let length = text.utf16.count
        var previous = -1
        for token in tokenizer.tokens {
            #expect(token.range.lowerBound >= 0 && token.range.upperBound <= length && !token.range.isEmpty, "\(name)")
            #expect(token.range.lowerBound >= previous, "\(name): tokens are ordered")
            previous = token.range.lowerBound
        }
        // The same note with CRLF or CR line endings gives the same kinds.
        for ending in ["\r\n", "\r"] where !text.utf16.contains(0x0D) {
            let converted = text.replacingOccurrences(of: "\n", with: ending)
            #expect(MarkdownTokenizer(converted).tokens.map(\.kind) == tokenizer.tokens.map(\.kind), "\(name)")
        }
        // Typing a fence at the top and removing it again, and deleting the first line.
        var edited = tokenizer
        edited.replace(0..<0, with: "```\n")
        #expect(edited.tokens == MarkdownTokenizer("```\n" + text).tokens, "\(name)")
        edited.replace(0..<4, with: "")
        #expect(edited.tokens == tokenizer.tokens, "\(name)")
        edited.replace(0..<((Array(text.utf16).firstIndex(of: 0x0A) ?? -1) + 1), with: "")
        #expect(edited.tokens == MarkdownTokenizer(edited.text).tokens, "\(name)")
    }
}

@Test func everySampleNoteSurvivesRandomEdits() {
    var rng = SplitMix64(state: 5)
    for (name, original) in vaultNotes() {
        var text = original
        var tokenizer = MarkdownTokenizer(text)
        for _ in 0..<15 {
            let edit = randomEdit(in: text, &rng)
            tokenizer.replace(edit.range, with: edit.replacement)
            text = applying(edit, to: text)
            #expect(tokenizer.tokens == MarkdownTokenizer(text).tokens, "\(name)")
        }
    }
}

@Test func sampleVaultTags() throws {
    let tags = texts(try note("format/Tagy.md"), .tag)
    for expected in [
        "#kolo", "#servis-kola", "#servis_kola", "#q4", "#oblast/dilna/naradi", "#údržba", "#Zahrada", "#face",
    ] {
        #expect(tags.contains(expected), "\(expected)")
    }
    for unexpected in ["#2026", "#1abc", "#neni-tag", "#skryty", "#ff0000", "#1f6feb", "#sekce", "#kotva", "#Platné"] {
        #expect(!tags.contains(unexpected), "\(unexpected)")
    }
    #expect(tags.contains("#konec-vety"))
    #expect(!tags.contains("#konec-vety."))
}

@Test func sampleVaultBadgesAndCallouts() throws {
    let badges = texts(try note("format/Badge.md"), .badge)
    #expect(badges.count == 15)
    #expect(!badges.contains { $0.contains("jina-trida") })
    let callouts = texts(try note("format/Callouty.md"), .calloutMarker)
    #expect(callouts.contains("[!warning]+") && callouts.contains("[!tip]-") && callouts.contains("[!WARNING]"))
    #expect(
        callouts.contains("[!Něco]{.red.home}-") && callouts.contains("[!Trhni si]") && callouts.contains("[!tip]{}"))
    #expect(callouts.contains("[!you]") && callouts.contains("[!agent]"))
}

@Test func sampleVaultTablesAndComments() throws {
    let tables = try note("format/Tabulky.md")
    #expect(texts(tables, .tableDelimiter).count == 9)
    #expect(texts(tables, .tableHeader).count == 9)
    let extra = try note("format/Dalsi prvky.md")
    #expect(texts(extra, .toc) == ["${toc}"])
    #expect(texts(extra, .highlight) == ["==zvýrazněné slovo==", "==více slov ve zvýraznění=="])
    #expect(!texts(extra, .tag).contains("#skrytytag"))
    // The unclosed `%%` stays text, the multi-line comment is a comment.
    #expect(texts(extra, .comment).contains("%% skrytý text %%"))
    #expect(texts(extra, .blockID) == ["^shrnuti"])
}

@Test func sampleVaultFormatEdgeCases() throws {
    // CRLF and BOM notes keep their frontmatter.
    #expect(texts(try note("format/CRLF.md"), .frontmatterDelimiter).count == 2)
    #expect(texts(try note("format/BOM.md"), .frontmatterDelimiter).count == 2)
    #expect(MarkdownTokenizer(try note("format/Prazdna.md")).tokens.isEmpty)
    let tasks = try note("tasks/Okrajove pripady.md")
    #expect(texts(tasks, .taskCheckbox(.open)).count > 10)
    #expect(texts(tasks, .priority(level: 3)).count >= 2)
}

import Testing

@testable import IndexKit

@Suite struct NoteChunkerTests {
    private func chunks(_ text: String, title: String = "T") -> [NoteChunk] {
        let parsed = NoteParser.parse(text: text, path: "T.md", mtime: 0, size: 0, hash: "h")
        return parsed.chunks
    }

    @Test func aNewChunkStartsAtEveryHeading() {
        let result = chunks(
            "# Plan\n\nUvod plan.\n\n## Fáze\n\nPrvní fáze.\n\n### Detail\n\nDetail fáze.\n\n## Konec\n\nHotovo.\n")
        #expect(result.map(\.heading) == ["Plan", "Plan › Fáze", "Plan › Fáze › Detail", "Plan › Konec"])
        #expect(result.map(\.text) == ["Uvod plan.", "První fáze.", "Detail fáze.", "Hotovo."])
        #expect(result.map(\.ordinal) == [0, 1, 2, 3])
        #expect(result.map(\.line) == [2, 6, 10, 14])
    }

    @Test func frontmatterAndCodeFencesAreNotHeadings() {
        let text = "---\ntitle: X\ntags: [a]\n---\n\nText před.\n\n```\n# not a heading\n```\n\n## Real\n\nText.\n"
        let result = chunks(text)
        #expect(!result.contains { $0.text.contains("title") })
        #expect(result.map(\.heading) == [nil, "Real"])
        #expect(result[0].text.contains("not a heading"))
    }

    @Test func markdownSyntaxIsDropped() {
        let result = chunks(
            "- [ ] Koupit **řetěz** ve [[Servis kola|servisu]] a [obchodě](https://example.com) ![[foto.png]] %%skryté%%\n"
        )
        #expect(result.first?.text == "Koupit řetěz ve servisu a obchodě")
    }

    @Test func aLongSectionIsCutAtParagraphsAndSentences() {
        let sentence = "Toto je věta o servisu kola, která má přibližně osmdesát znaků. "
        let paragraph = String(repeating: sentence, count: 6)
        let text = "# A\n\n" + (0..<4).map { _ in paragraph }.joined(separator: "\n\n") + "\n"
        let result = chunks(text)
        #expect(result.count > 3)
        #expect(result.allSatisfy { $0.text.count <= NoteChunker.maxCharacters })
        // Nothing is lost.
        let words = result.flatMap { $0.text.split(whereSeparator: { $0 == " " || $0 == "\n" }) }
        #expect(words.count == 4 * 6 * sentence.split(separator: " ").count)
    }

    @Test func aWordLongerThanTheLimitStillMakesChunks() {
        let result = chunks("# A\n\n" + String(repeating: "x", count: 2_000) + "\n")
        #expect(!result.isEmpty)
    }

    @Test func emptyAndSyntaxOnlyNotesHaveNoChunks() {
        #expect(chunks("").isEmpty)
        #expect(chunks("# Jen nadpis\n").isEmpty)
        #expect(chunks("---\n---\n\n***\n").isEmpty)
    }

    @Test func theHashFollowsTheEmbeddedText() {
        let first = chunks("# A\n\nStejný text.\n")
        let same = chunks("# A\n\nStejný text.\n\nJiný odstavec níže, ale v téže sekci.\n")
        let other = chunks("# B\n\nStejný text.\n")
        #expect(first[0].hash != same[0].hash)  // the section is one chunk, its text grew
        #expect(first[0].hash != other[0].hash)  // the heading is part of what is embedded
        #expect(first[0].hash == chunks("# A\n\nStejný text.\n")[0].hash)
    }
}

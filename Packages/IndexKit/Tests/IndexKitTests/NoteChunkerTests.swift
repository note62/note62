import Foundation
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

    @Test func chunksOfALongParagraphStartOnTheirOwnSourceLines() {
        // One paragraph of 40 lines; every line is a sentence of about 60 characters, so it is cut in pieces.
        let lines = (0..<40).map { "Veta cislo \($0) o servisu kola a jeho oprave dnes." }
        let result = chunks(lines.joined(separator: "\n") + "\n")
        #expect(result.count > 2)
        #expect(result.map(\.line) == result.map(\.line).sorted())
        #expect(Set(result.map(\.line)).count == result.count)
        for chunk in result {
            // The first words of a chunk are those of the line it says it starts on.
            #expect(chunk.text.hasPrefix(lines[chunk.line]), "line \(chunk.line): \(chunk.text.prefix(30))")
        }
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

    @Test func lineEndingsOfAnyKindGiveTheSameChunksAsLF() throws {
        let lf =
            "---\ntags: [a]\n---\n\n# Plan\n\nÚvod plánu.\n\n## Fáze\n\nPrvní fáze s [[odkazem]].\n\n```\n# kód\n```\n"
        let expected = chunks(lf)
        #expect(expected.map(\.heading) == ["Plan", "Plan › Fáze"])
        for ending in ["\r\n", "\r"] {
            let result = chunks(lf.replacingOccurrences(of: "\n", with: ending))
            #expect(result.map(\.heading) == expected.map(\.heading), "ending \(ending.debugDescription)")
            #expect(result.map(\.text) == expected.map(\.text))
            #expect(result.map(\.line) == expected.map(\.line))
        }
        // The fixture of the vault with CRLF: its text is not one line and its frontmatter is not text.
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/SampleVault/format/CRLF.md")
        let fixture = chunks(try String(contentsOf: url, encoding: .utf8))
        #expect(fixture.first?.heading == "Konce řádků CRLF")
        #expect(fixture.first?.text.contains("tags:") == false)
        #expect(fixture.first?.text.contains("\r") == false)
        #expect(fixture.first?.text.contains("Soubor má konce řádků CRLF") == true)
    }

    @Test func anUnclosedEmbedDoesNotSwallowTheRestOfTheLine() {
        let result = chunks("Před ![[foto.png a po něm zbývá text.\n")
        #expect(result.first?.text.contains("zbývá text") == true)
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

@Suite struct VectorMathTests {
    private func random(_ seed: UInt64, count: Int = 512) -> [Float] {
        var generator = SeededGenerator(state: seed)
        return VectorMath.normalized((0..<count).map { _ in Float.random(in: -1...1, using: &generator) })
    }

    @Test func storedVectorsAreSmallAndCloseToTheOriginal() {
        let vector = random(1)
        let data = VectorMath.encode(vector)
        #expect(data.count == 4 + 512)
        let decoded = VectorMath.decode(data)
        #expect(decoded.count == 512)
        let error = zip(vector, decoded).map { abs($0 - $1) }.max() ?? 1
        #expect(error < 0.005)
    }

    @Test func theScoreOfAStoredVectorIsTheCosine() {
        var scorer = VectorScorer(query: random(2))
        for seed in UInt64(3)..<UInt64(20) {
            let other = random(seed)
            let exact = zip(scorer.query, other).reduce(0) { $0 + $1.0 * $1.1 }
            let stored = VectorMath.encode(other)
            let score = stored.withUnsafeBytes { scorer.score($0) }
            #expect(abs(score - exact) < 0.01)
        }
        // Itself, and a vector of another length or an empty one.
        let same = VectorMath.encode(scorer.query)
        #expect(abs(same.withUnsafeBytes { scorer.score($0) } - 1) < 0.01)
        #expect(Data([1, 2, 3]).withUnsafeBytes { scorer.score($0) } == 0)
        var zeroScorer = VectorScorer(query: [1, 0, 0])
        #expect(VectorMath.encode([0, 0, 0]).withUnsafeBytes { zeroScorer.score($0) } == 0)
    }
}

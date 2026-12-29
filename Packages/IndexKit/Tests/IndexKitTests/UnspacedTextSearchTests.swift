import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// Words inside sentences of languages that put no spaces between words (#1518). All texts are made up.
@Suite struct UnspacedTextSearchTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    private static let longJapanese =
        String(repeating: "これは長い文章の一部です。天気がとても良い。\n", count: 400)
        + "来週は大阪で新しい企画の説明があります。\n"
        + String(repeating: "それからまた普通の文章が続きます。\n", count: 50)

    init() async throws {
        env = try TestVault()
        try env.write("ja.md", "# 予定\n\n今日は東京で会議があります。資料を忘れないこと。\n\n![[scan.png]]\n")
        try env.write("zh.md", "# 计划\n\n我们明天在东京开会议。请带上文件。\n")
        try env.write("title-ja.md", "# 春の旅行計画メモ\n\nなにもない。\n")
        try env.write("title-zh.md", "# 我的旅游笔记\n\n空白。\n")
        try env.write("mixed.md", "# Mixed\n\n新しいiPhoneを2026年に買う予定。Kódは東京Towerの近く。\n")
        try env.write("wide.md", "# Wide\n\n会場はＡＢＣホールです。ﾃｽﾄﾃﾞｰﾀを使う。\n")
        try env.write("long.md", "# 長文\n\n" + Self.longJapanese)
        try env.write("cs.md", "# Úkoly\n\nPříliš žluťoučký kůň zavolá do servisu kola.\n")
        try env.write("ko.md", "# 메모\n\n내일 서울에서 회의가 있습니다.\n")
        try env.write("data.json", "{\"place\": \"明日は京都駅で集合\"}")
        try env.writeData("attachments/scan.png", Data([0x89, 0x50]))
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
        try await readAttachments(index)
    }

    private func readAttachments(_ index: VaultIndex) async throws {
        let extractor = FakeExtractor(texts: ["scan.png": "領収書は経理部門に提出してください。发票请交给财务部门。"])
        try await IndexEnricher(vault: env.vault, index: index, embedder: nil, extractor: extractor).run()
    }

    private func marked(_ snippet: Snippet) -> [String] { snippet.highlights.map { String(snippet.text[$0]) } }

    /// The one note that is found, with the word marked in an excerpt that reads like the text.
    private func expect(
        _ query: String, in path: String, marks: [String]? = nil, excerpt: String? = nil,
        prefixLast: Bool = true, _ location: SourceLocation = #_sourceLocation
    ) async throws {
        let hits = try await index.search(query, prefixLast: prefixLast)
        #expect(hits.map(\.note.path) == [path], "\(query)", sourceLocation: location)
        guard let snippet = hits.first?.snippet else { return }
        #expect(marked(snippet) == marks ?? [query], "\(query)", sourceLocation: location)
        #expect(!snippet.text.unicodeScalars.contains("\u{1F}"), sourceLocation: location)
        if let excerpt { #expect(snippet.text.contains(excerpt), "\(snippet.text)", sourceLocation: location) }
    }

    // MARK: Text, title, attachment

    @Test func aWordInsideAJapaneseSentenceIsFound() async throws {
        try await expect("会議があり", in: "ja.md", excerpt: "今日は東京で会議があります。")
        try await expect("資料", in: "ja.md", excerpt: "資料を忘れないこと")
        try await expect("忘", in: "ja.md")
        try await expect("今日は", in: "ja.md")
        try await expect("資料", in: "ja.md", prefixLast: false)
        try await expect("\"で会議\"", in: "ja.md", marks: ["で会議"])
    }

    @Test func aWordInsideAChineseSentenceIsFound() async throws {
        try await expect("会议", in: "zh.md", excerpt: "我们明天在东京开会议。")
        try await expect("东京", in: "zh.md")
        try await expect("明天 文件", in: "zh.md", marks: ["明天", "文件"])
    }

    @Test func aWordInsideATitleIsFound() async throws {
        try await expect("旅行", in: "title-ja.md", excerpt: "春の旅行計画メモ")
        try await expect("メモ", in: "title-ja.md")
        try await expect("旅游", in: "title-zh.md", excerpt: "我的旅游笔记")
    }

    @Test func aWordInsideTheTextOfAnAttachmentIsFound() async throws {
        for (word, excerpt) in [("経理", "領収書は経理部門に提出"), ("财务", "发票请交给财务部门")] {
            let hits = try await index.searchAttachments(word)
            #expect(hits.map(\.attachment.path) == ["attachments/scan.png"], "\(word)")
            #expect(hits.first?.notes.map(\.path) == ["ja.md"])
            let snippet = try #require(hits.first?.snippet)
            #expect(marked(snippet) == [word])
            #expect(snippet.text.contains(excerpt), "\(snippet.text)")
        }
        let data = try await index.searchDataFiles("京都駅")
        #expect(data.map(\.note.path) == ["data.json"])
        #expect(data.first.map { marked($0.snippet) } == ["京都駅"])
        #expect(try await index.hybridSearch("経理").map(\.note.path) == ["ja.md"])
    }

    /// A long note gets its excerpt from `SnippetBuilder`.
    @Test func aWordInsideALongNoteIsFoundWithItsPlace() async throws {
        #expect(Self.longJapanese.utf8.count > VaultIndex.longNoteBytes)
        try await expect("企画", in: "long.md", excerpt: "来週は大阪で新しい企画の説明があります")
        try await expect("大阪 説明", in: "long.md", marks: ["大阪", "説明"])
        // Only in the title.
        try await expect("長文", in: "long.md")
    }

    /// The characters must follow each other: the characters of a word spread over the text are not the word.
    @Test func charactersApartAreNotAWord() async throws {
        #expect(try await index.search("京東").isEmpty)
        #expect(try await index.search("会資").isEmpty)
        #expect(try await index.search("東議").isEmpty)
    }

    // MARK: Mixed text, width

    @Test func wordsOfOtherScriptsInsideASentenceAreFound() async throws {
        try await expect("iphone", in: "mixed.md", marks: ["iPhone"], excerpt: "新しいiPhoneを2026年に")
        try await expect("2026", in: "mixed.md")
        try await expect("iPhoneを", in: "mixed.md")
        try await expect("kod", in: "mixed.md", marks: ["Kód"])
        try await expect("東京tow", in: "mixed.md", marks: ["東京Tower"])
        try await expect("買う tower", in: "mixed.md", marks: ["買う", "Tower"])
    }

    /// Other widths are found as they are written (they are not made equal to the usual ones).
    @Test func otherWidthsAreFoundAsWritten() async throws {
        try await expect("ホール", in: "wide.md")
        try await expect("ＡＢＣ", in: "wide.md")
        try await expect("ﾃﾞｰﾀ", in: "wide.md")
    }

    // MARK: Other languages

    @Test func otherLanguagesAreFoundAsBefore() async throws {
        try await expect("zlutoucky kun", in: "cs.md", marks: ["žluťoučký", "kůň"])
        try await expect("회의", in: "ko.md", marks: ["회의가"])
        #expect(try await index.search("울에서").isEmpty)
        for text in ["Příliš žluťoučký kůň 🚲", "내일 서울에서", "Привіт, світе", "ไทย\u{200B}ไทย", "", "a-b_c"] {
            #expect(UnspacedText.separated(text) == text)
            #expect(!UnspacedText.contains(text))
        }
        #expect(FTSQuery.match("úkol 서울", prefixLast: true) == "\"úkol\" \"서울\"*")
    }

    @Test func charactersAreSeparatedOnce() {
        let mark = "\u{1F}"
        #expect(UnspacedText.separated("東京で") == "東\(mark)京\(mark)で")
        #expect(UnspacedText.separated("、東。 京\n") == "、東。 京\n")
        #expect(UnspacedText.separated("aを1") == "a\(mark)を\(mark)1")
        #expect(UnspacedText.separated("々ー𠮷ｶﾞ") == "々\(mark)ー\(mark)𠮷\(mark)ｶ\(mark)ﾞ")
        // The mark in a text of the user stays a separator of words, and a visible one.
        #expect(UnspacedText.separated("a\(mark)b") == "a b")
    }

    /// The tokenizer of SQLite and the one of `SnippetBuilder` find the same words.
    @Test func theExcerptBuilderSplitsLikeTheIndex() throws {
        let builder = try #require(SnippetBuilder(query: "京 tow", prefixLast: true))
        #expect(builder.snippet(in: "東京Towerへ")?.contains("東\u{2}京\u{3}\u{2}Tower\u{3}へ") == true)
        // The stored form (with the separators) gives the same excerpt.
        let text = "明日は東京Towerへ行く。"
        let stored = try #require(builder.snippet(in: UnspacedText.separated(text)))
        #expect(FTSQuery.snippet(stored) == FTSQuery.snippet(try #require(builder.snippet(in: text))))
    }

    // MARK: An index made before

    /// Puts the full text tables into the state an earlier build left them in.
    private func makeOld(_ index: VaultIndex) async throws {
        try await index.write { db in
            for (table, columns) in [("notes_fts", ["title", "body"]), ("attachment_fts", ["text"])] {
                for column in columns {
                    try db.execute(sql: "UPDATE \(table) SET \(column) = replace(\(column), char(31), '')")
                }
            }
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v8'")
        }
        try index.close()
    }

    @Test func anOlderIndexIsBroughtUpToDateAndKeepsWhatItKnows() async throws {
        let note = try #require(try await index.note(atPath: "ja.md"))
        try await makeOld(index)

        let reopened = try env.openIndex()
        #expect(!reopened.wasRebuilt)
        #expect(try await reopened.note(atPath: "ja.md")?.id == note.id)
        // Before the notes are read again: other languages are found, and so is the text of attachments.
        #expect(try await reopened.search("kun").map(\.note.path) == ["cs.md"])
        #expect(try await reopened.searchAttachments("経理").count == 1)
        #expect(try await reopened.searchDataFiles("京都駅").count == 1)

        let again = VaultIndexer(vault: env.vault, index: reopened)
        try await again.sync()
        #expect(try await reopened.search("会議").map(\.note.path) == ["ja.md"])
        #expect(try await reopened.search("旅游").map(\.note.path) == ["title-zh.md"])
        #expect(try await reopened.note(atPath: "ja.md")?.id == note.id)
        #expect(try await again.sync().changedAnything == false)
    }

    /// A vault without such text has nothing to read again.
    @Test func anOlderIndexWithoutSuchTextIsNotReadAgain() async throws {
        let other = try TestVault()
        try other.write("cs.md", "# Úkoly\n\nZavolat do servisu kola.\n")
        let first = try other.openIndex()
        try await VaultIndexer(vault: other.vault, index: first).sync()
        try await makeOld(first)
        let reopened = try other.openIndex()
        #expect(try await VaultIndexer(vault: other.vault, index: reopened).sync().changedAnything == false)
        #expect(try await reopened.search("servis").count == 1)
    }
}

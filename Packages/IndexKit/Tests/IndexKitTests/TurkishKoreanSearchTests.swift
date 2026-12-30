import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// The Turkish letters `ı`, `I`, `İ`, `i` and Korean words inside compounds (#1571). All texts are made up.
@Suite struct TurkishKoreanSearchTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    private static let longTurkish =
        String(repeating: "Bu uzun bir metnin parçasıdır.\n", count: 700)
        + "Yarın KAPI boyanacak.\n" + String(repeating: "Sonra yine sıradan cümleler gelir.\n", count: 50)
    private static let longKorean =
        String(repeating: "이것은 긴 글의 한 부분이다.\n", count: 700)
        + "다음 주에 신제품발표회를 준비한다.\n" + String(repeating: "그리고 평범한 문장이 이어진다.\n", count: 50)

    init() async throws {
        env = try TestVault()
        try env.write("tr-lower.md", "# Notlar\n\nMutfakta ışık yanıyor, kapı açık.\n\n![[scan.png]]\n")
        try env.write("tr-upper.md", "# Tabela\n\nIŞIK SÖNDÜ, KAPI KAPALI.\n")
        try env.write("tr-city.md", "# ISPARTA gezisi\n\nGül bahçesi.\n")
        try env.write("tr-dotted.md", "# Şehir\n\nİzmir ve izin günleri.\n")
        try env.write("tr-long.md", "# Uzun\n\n" + Self.longTurkish)
        try env.write("ko.md", "# 메모\n\n주간회의록을 어제 정리했다.\n")
        try env.write("ko-title.md", "# 여름휴가계획표\n\n아직 없음.\n")
        try env.write("ko-mixed.md", "# 섞인 글\n\n새로운iPhone을 2026년에 산다.\n")
        try env.write("ko-long.md", "# 장문\n\n" + Self.longKorean)
        try env.write("cs.md", "# Úkoly\n\nPříliš žluťoučký kůň zavolá do servisu kola.\n")
        try env.write("en.md", "# Garden\n\nWatering INSIDE the greenhouse is finished.\n")
        try env.write("data.json", "{\"yer\": \"KIYI yolu\", \"place\": \"중앙도서관앞\"}")
        try env.writeData("attachments/scan.png", Data([0x89, 0x50]))
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
        let extractor = FakeExtractor(texts: ["scan.png": "FATURA TARIHI yarın. 東京 영수증보관함에 넣는다."])
        try await IndexEnricher(vault: env.vault, index: index, embedder: nil, extractor: extractor).run()
    }

    private func marked(_ snippet: Snippet) -> [String] { snippet.highlights.map { String(snippet.text[$0]) } }

    private func paths(_ query: String, prefixLast: Bool = true) async throws -> [String] {
        try await index.search(query, prefixLast: prefixLast).map(\.note.path).sorted()
    }

    /// The one note that is found, with the words marked in an excerpt that reads like the text.
    private func expect(
        _ query: String, in path: String, marks: [String], excerpt: String? = nil, prefixLast: Bool = true,
        _ location: SourceLocation = #_sourceLocation
    ) async throws {
        let hits = try await index.search(query, prefixLast: prefixLast)
        #expect(hits.map(\.note.path) == [path], "\(query)", sourceLocation: location)
        guard let snippet = hits.first?.snippet else { return }
        #expect(marked(snippet) == marks, "\(query)", sourceLocation: location)
        if let excerpt { #expect(snippet.text.contains(excerpt), "\(snippet.text)", sourceLocation: location) }
    }

    // MARK: Turkish

    @Test func theFourLettersFindEachOther() async throws {
        for query in ["ışık", "IŞIK", "Işık", "isik", "İŞİK", "ışik"] {
            #expect(try await paths(query, prefixLast: false) == ["tr-lower.md", "tr-upper.md"], "\(query)")
        }
        for query in ["ısparta", "ISPARTA", "Isparta", "isparta", "İsparta"] {
            #expect(try await paths(query) == ["tr-city.md"], "\(query)")
        }
        for query in ["izmir", "İZMİR", "IZMIR", "ızmır", "ızm"] {
            #expect(try await paths(query) == ["tr-dotted.md"], "\(query)")
        }
        #expect(try await paths("\"kapı açık\"") == ["tr-lower.md"])
        #expect(try await paths("\"kapi kapali\"") == ["tr-upper.md"])
    }

    /// The excerpt shows the letters as they are written, and the whole word is marked, also when it ends with `ı`.
    @Test func theExcerptKeepsTheLetters() async throws {
        try await expect(
            "kapi acik", in: "tr-lower.md", marks: ["kapı", "açık"], excerpt: "Mutfakta ışık yanıyor, kapı açık.")
        try await expect(
            "söndü kapı", in: "tr-upper.md", marks: ["SÖNDÜ", "KAPI"], excerpt: "IŞIK SÖNDÜ, KAPI KAPALI.")
        try await expect("ısparta", in: "tr-city.md", marks: ["ISPARTA"], excerpt: "ISPARTA gezisi")
    }

    /// A long note gets its excerpt from `SnippetBuilder`.
    @Test func aLongTurkishNoteIsFoundWithItsPlace() async throws {
        #expect(Self.longTurkish.utf8.count > VaultIndex.longNoteBytes)
        try await expect("yarin kapı boya", in: "tr-long.md", marks: ["Yarın", "KAPI", "boyanacak"])
        let hit = try #require(try await index.search("siradan").first)
        #expect(marked(hit.snippet).first == "sıradan")
        #expect(hit.snippet.text.contains("Sonra yine sıradan cümleler gelir."))
    }

    // MARK: Korean

    @Test func aKoreanWordInsideACompoundIsFound() async throws {
        try await expect("회의", in: "ko.md", marks: ["회의"], excerpt: "주간회의록을 어제 정리했다.")
        try await expect("회의록", in: "ko.md", marks: ["회의록"], prefixLast: false)
        try await expect("휴가", in: "ko-title.md", marks: ["휴가"], excerpt: "여름휴가계획표")
        try await expect("발표회", in: "ko-long.md", marks: ["발표회"], excerpt: "다음 주에 신제품발표회를 준비한다.")
    }

    @Test func everyKoreanWordOfAQueryMatchesTheBeginning() async throws {
        try await expect("주간 정리", in: "ko.md", marks: ["주간", "정리"])
        try await expect("정리 주간", in: "ko.md", marks: ["주간", "정리"])
        try await expect("회의 어제", in: "ko.md", marks: ["회의", "어제"], prefixLast: false)
        try await expect("신제품 준비", in: "ko-long.md", marks: ["신제품", "준비"])
        #expect(try await paths("회의 휴가").isEmpty)
    }

    @Test func wordsOfOtherScriptsInsideAKoreanSentenceAreFound() async throws {
        try await expect("iphone", in: "ko-mixed.md", marks: ["iPhone"], excerpt: "새로운iPhone을 2026년에 산다.")
        try await expect("2026년", in: "ko-mixed.md", marks: ["2026년"])
        try await expect("로운iph", in: "ko-mixed.md", marks: ["로운iPhone"])
    }

    /// macOS may keep the name of a file decomposed, and the name is the title of a note without a heading.
    @Test func aDecomposedFileNameIsFound() async throws {
        let other = try TestVault()
        try other.write("자전거수리.md".decomposedStringWithCanonicalMapping, "Nothing.\n")
        let first = try other.openIndex()
        try await VaultIndexer(vault: other.vault, index: first).sync()
        #expect(try await first.search("수리").count == 1)
        try await makeOld(first, title: "자전거수리".decomposedStringWithCanonicalMapping)
        let reopened = try other.openIndex()
        try await VaultIndexer(vault: other.vault, index: reopened).sync()
        #expect(try await reopened.search("수리").count == 1)
    }

    /// The syllables must follow each other.
    @Test func syllablesApartAreNotAWord() async throws {
        #expect(try await paths("의회").isEmpty)
        #expect(try await paths("주회").isEmpty)
    }

    // MARK: Attachments and data files

    @Test func attachmentsAndDataFilesAreFoundTheSame() async throws {
        for (query, mark) in [("tarıhı", "TARIHI"), ("yarin", "yarın"), ("보관함", "보관함"), ("東京", "東京")] {
            let hits = try await index.searchAttachments(query)
            #expect(hits.map(\.attachment.path) == ["attachments/scan.png"], "\(query)")
            let snippet = try #require(hits.first?.snippet)
            #expect(marked(snippet) == [mark])
            #expect(snippet.text == "FATURA TARIHI yarın. 東京 영수증보관함에 넣는다.")
        }
        for (query, mark) in [("kıyı", "KIYI"), ("도서관", "도서관")] {
            let hits = try await index.searchDataFiles(query)
            #expect(hits.map(\.note.path) == ["data.json"], "\(query)")
            #expect(hits.first.map { marked($0.snippet) } == [mark])
        }
        #expect(try await index.hybridSearch("보관함").map(\.note.path) == ["tr-lower.md"])
    }

    // MARK: Other languages

    @Test func otherLanguagesAreFoundAsBefore() async throws {
        try await expect("zlutoucky kun", in: "cs.md", marks: ["žluťoučký", "kůň"])
        try await expect("inside FINISH", in: "en.md", marks: ["INSIDE", "finished"])
        // Only the last word is a prefix, and a word inside another is not found.
        #expect(try await paths("wat inside").isEmpty)
        #expect(try await paths("house").isEmpty)
        for text in [
            "Příliš žluťoučký kůň IN in", "The quick brown fox I am", "İi", "ß ŋ", "Їжак", "東\u{1F}京", "", "i\u{32E}",
        ] {
            #expect(DotlessI.stored(text).utf8.elementsEqual(text.utf8))
            #expect(DotlessI.restored(text).utf8.elementsEqual(text.utf8))
        }
        for text in ["Příliš žluťoučký kůň IN in", "The quick brown fox I am"] {
            #expect(IndexText.stored(text).utf8.elementsEqual(text.utf8))
            let words = text.split(separator: " ").map { "\"\($0)\"" }
            #expect(FTSQuery.match(text, prefixLast: false) == words.joined(separator: " "))
        }
    }

    @Test func theStoredFormGivesTheTextBack() {
        for text in ["ısı ılık KAPI kapı", "주간회의록을 kapı 東京", "ı", "ı\u{308}ı"] {
            #expect(IndexText.stored(text) != text)
            #expect(IndexText.original(IndexText.stored(text)).utf8.elementsEqual(text.utf8))
        }
    }

    /// The tokenizer of SQLite and the one of `SnippetBuilder` find the same words, in the written and the stored form.
    @Test func theExcerptBuilderSplitsLikeTheIndex() throws {
        let text = "Yarın KAPI ve kapı, 주간회의록."
        for (query, marks) in [("kapı", ["KAPI", "kapı"]), ("KAPI", ["KAPI", "kapı"]), ("회의", ["회의"])] {
            let builder = try #require(SnippetBuilder(query: query, prefixLast: true))
            for form in [text, IndexText.stored(text)] {
                let snippet = FTSQuery.snippet(try #require(builder.snippet(in: form)))
                #expect(snippet.text == "Yarın KAPI ve kapı, 주간회의록")
                #expect(marked(snippet) == marks)
            }
        }
    }

    // MARK: An index made before

    /// Puts the full text tables into the state an earlier build left them in: Korean and `ı` as they are written.
    private func makeOld(_ index: VaultIndex, title: String? = nil) async throws {
        try await index.write { db in
            for (table, columns) in [("notes_fts", ["title", "body"]), ("attachment_fts", ["text"])] {
                let rows = try Row.fetchAll(db, sql: "SELECT rowid AS id, * FROM \(table)")
                for row in rows {
                    let id: Int64 = row["id"]
                    for column in columns {
                        let plain = FTSQuery.snippet(row[column]).text
                        // Japanese was already stored with separators.
                        let old = plain.replacingOccurrences(of: "東京", with: "東\u{1F}京")
                        try db.execute(
                            sql: "UPDATE \(table) SET \(column) = ? WHERE rowid = ?", arguments: [old, id])
                    }
                }
            }
            if let title { try db.execute(sql: "UPDATE notes_fts SET title = ?", arguments: [title]) }
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v9'")
        }
        try index.close()
    }

    @Test func anOlderIndexIsBroughtUpToDateAndKeepsWhatItKnows() async throws {
        let note = try #require(try await index.note(atPath: "ko.md"))
        try await makeOld(index)

        let reopened = try env.openIndex()
        #expect(!reopened.wasRebuilt)
        // Before the notes are read again: other languages are found, and so is the text of attachments.
        #expect(try await reopened.search("kun").map(\.note.path) == ["cs.md"])
        for query in ["보관함", "tarıhı", "yarin", "東京"] {
            let hits = try await reopened.searchAttachments(query)
            #expect(hits.count == 1, "\(query)")
            #expect(hits.first?.snippet.text == "FATURA TARIHI yarın. 東京 영수증보관함에 넣는다.")
        }
        #expect(try await reopened.searchDataFiles("도서관").count == 1)

        let again = VaultIndexer(vault: env.vault, index: reopened)
        try await again.sync()
        #expect(try await reopened.search("회의").map(\.note.path) == ["ko.md"])
        #expect(try await reopened.search("kapi acik").map(\.note.path) == ["tr-lower.md"])
        #expect(try await reopened.note(atPath: "ko.md")?.id == note.id)
        #expect(try await again.sync().changedAnything == false)
    }

    /// A vault without such text has nothing to read again, also one with Japanese that is up to date.
    @Test func anOlderIndexWithoutSuchTextIsNotReadAgain() async throws {
        let other = try TestVault()
        try other.write("cs.md", "# Úkoly\n\nZavolat do servisu kola. IN, in, İ.\n")
        try other.write("ja.md", "# 東京\n\n東京\n")
        let first = try other.openIndex()
        try await VaultIndexer(vault: other.vault, index: first).sync()
        try await makeOld(first)
        let reopened = try other.openIndex()
        #expect(try await VaultIndexer(vault: other.vault, index: reopened).sync().changedAnything == false)
        #expect(try await reopened.search("servis").count == 1)
        #expect(try await reopened.search("京").count == 1)
    }
}

import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// The snippet of a hit in a very long note (issue 225): it holds the searched words, it is short, and the notes that
/// are found and their order are what the plain FTS query gives.
@Suite struct LongNoteSnippetTests {
    let env: TestVault
    let index: VaultIndex

    /// About 1 MB of words that do not match the queries below.
    private static let filler: String = {
        let line = "Obyčejný odstavec s textem o zahradě, kole a servisu, dlouhý řádek bez hledaného výrazu.\n"
        return String(repeating: line, count: 1_000_000 / line.utf8.count + 1)
    }()

    init() async throws {
        env = try TestVault()
        try env.write("Long/End.md", "# Konec\n\n" + Self.filler + "\nNa úplném konci je Žlutý kůň a ještě něco.\n")
        try env.write("Long/Start.md", "# Začátek\n\nŽlutý kůň hned na začátku.\n\n" + Self.filler)
        try env.write("Short/Short.md", "# Krátká\n\nMalý žlutý kůň, který je v krátké poznámce.\n")
        try env.write("Long/Other.md", "# Jiná\n\n" + Self.filler + "\nSlovo pozdní se najde až na konci.\n")
        index = try env.openIndex()
        try await VaultIndexer(vault: env.vault, index: index).sync()
    }

    private func text(_ snippet: Snippet, _ range: Range<String.Index>) -> String { String(snippet.text[range]) }

    @Test func aMatchAtTheEndOfAMegabyteNoteIsInTheSnippet() async throws {
        let hits = try await index.search("pozdní")
        let hit = try #require(hits.first)
        #expect(hit.note.path == "Long/Other.md")
        #expect(hit.note.size > 1_000_000)
        #expect(hit.snippet.text.contains("pozdní"))
        #expect(hit.snippet.text.count < 300)
        #expect(hit.snippet.highlights.map { text(hit.snippet, $0) } == ["pozdní"])
    }

    @Test func diacriticsAndSeveralWordsAreFoundInALongNote() async throws {
        let hits = try await index.search("zlutoucky kun", prefixLast: false)
        #expect(hits.isEmpty)  // `žlutoucky` is not a word of the notes

        let found = try await index.search("ZLUTY kun")
        let end = try #require(found.first { $0.note.path == "Long/End.md" })
        #expect(end.snippet.text.count < 300)
        #expect(end.snippet.text.contains("Žlutý kůň"))
        #expect(end.snippet.highlights.map { text(end.snippet, $0) } == ["Žlutý", "kůň"])
        #expect(end.snippet.text.hasPrefix("…"))

        let phrase = try await index.search("\"žlutý kůň\"")
        let start = try #require(phrase.first { $0.note.path == "Long/Start.md" })
        #expect(start.snippet.text.hasPrefix("# Začátek"))
        #expect(start.snippet.text.contains("Žlutý kůň hned"))
        #expect(!start.snippet.text.hasPrefix("…"))
        #expect(start.snippet.text.hasSuffix("…"))
        #expect(start.snippet.highlights.map { text(start.snippet, $0) } == ["Žlutý kůň"])
    }

    @Test func aOneLetterPrefixGivesAShortSnippet() async throws {
        let hits = try await index.search("z")
        #expect(!hits.isEmpty)
        for hit in hits where hit.note.size > 1_000_000 {
            #expect(hit.snippet.text.count < 300)
            #expect(!hit.snippet.highlights.isEmpty)
            for range in hit.snippet.highlights {
                let folded = text(hit.snippet, range).folding(
                    options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                #expect(folded.hasPrefix("z"))
            }
        }
    }

    @Test func aShortNoteKeepsTheSnippetOfSQLite() async throws {
        let hit = try #require(try await index.search("zlutý kůň").first { $0.note.path == "Short/Short.md" })
        #expect(hit.snippet.text.contains("Malý žlutý kůň, který je v krátké poznámce."))
        #expect(hit.snippet.highlights.map { text(hit.snippet, $0) } == ["žlutý", "kůň"])
    }

    @Test func theNotesAndTheirOrderAreThoseOfTheQuery() async throws {
        for query in ["zlutý", "z", "kun", "\"žlutý kůň\"", "servisu", "zahrade kola", "nenalezeno"] {
            guard let match = FTSQuery.match(query, prefixLast: true) else { continue }
            let reference = try await index.read { db in
                try Row.fetchAll(
                    db,
                    sql: """
                        SELECT n.path, bm25(notes_fts, 5.0, 1.0) AS rank
                        FROM notes_fts JOIN notes n ON n.id = notes_fts.rowid
                        WHERE notes_fts MATCH ? ORDER BY rank, n.path_key LIMIT 50
                        """, arguments: [match]
                ).map { "\($0["path"] as String) \($0["rank"] as Double)" }
            }
            let hits = try await index.search(query)
            #expect(hits.map { "\($0.note.path) \($0.rank)" } == reference, "query \(query)")
        }
    }

    @Test func theBuilderMatchesLikeTheIndex() throws {
        let builder = try #require(SnippetBuilder(query: "kolo servis", prefixLast: true))
        let marked = try #require(builder.snippet(in: "Úvod. Servis kola a také KOLO ve sklepě; konec"))
        #expect(marked == "Úvod. \u{2}Servis\u{3} kola a také \u{2}KOLO\u{3} ve sklepě; konec")
        #expect(builder.snippet(in: "nic tu není") == nil)
        let prefix = try #require(SnippetBuilder(query: "serv", prefixLast: true))
        #expect(prefix.snippet(in: "Servis kola") == "\u{2}Servis\u{3} kola")
        let exact = try #require(SnippetBuilder(query: "serv", prefixLast: false))
        #expect(exact.snippet(in: "Servis kola") == nil)
    }

    @Test func aPhraseThatReachesBeyondTheWindowDoesNotBreakTheSnippet() throws {
        let builder = try #require(SnippetBuilder(query: "\"a b c\"", prefixLast: true))
        for gap in 8...16 {
            let text = "a b c " + String(repeating: "x ", count: gap) + "a b c a b c x y z q w e r t"
            let marked = try #require(builder.snippet(in: text), "gap \(gap)")
            #expect(marked.hasPrefix("\u{2}a b c\u{3}"))
            #expect(!marked.contains("\u{2}\u{2}"))
        }
        let overlapping = try #require(SnippetBuilder(query: "\"a a\"", prefixLast: true))
        #expect(overlapping.snippet(in: "a a a a a") == "\u{2}a a\u{3} \u{2}a a\u{3} a")
    }

    @Test func aWordTermDoesNotHideAPhraseStartingAtTheSameWord() throws {
        let builder = try #require(SnippetBuilder(query: "alpha \"alpha beta\"", prefixLast: false))
        let text = "alpha " + String(repeating: "x ", count: 40) + "alpha beta end"
        let marked = try #require(builder.snippet(in: text))
        #expect(marked.contains("\u{2}alpha beta\u{3}"))
        #expect(!marked.hasPrefix("\u{2}alpha\u{3}"))
    }

    @Test func theWordsOfAPhraseUseUpTheWindow() throws {
        let phrase = "a b c d e f g h i j"
        let builder = try #require(SnippetBuilder(query: "\"\(phrase)\"", prefixLast: false))
        let text = String(repeating: phrase + " ", count: 20)
        let marked = try #require(builder.snippet(in: text))
        let plain = marked.replacingOccurrences(of: "\u{2}", with: "").replacingOccurrences(of: "\u{3}", with: "")
        let words = plain.split(separator: " ").filter { $0 != "…" }.count
        // Two phrases: the window is full after the second one, and it is not cut inside it.
        #expect(words == 20)
    }

    @Test func aDateWithoutQuotesInALongNoteHasASnippet() async throws {
        let day = String(repeating: "Zápis ze dne 2024-05-11 a 2024-05-12 a 2024-05-12 a 2024-05-12.\n", count: 3)
        try env.write("Long/Diary.md", "# Deník\n\n" + Self.filler + day)
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let hit = try #require(try await index.search("2024-05-12").first { $0.note.path == "Long/Diary.md" })
        #expect(hit.snippet.text.count < 300)
        #expect(hit.snippet.highlights.map { text(hit.snippet, $0) }.contains("2024-05-12"))
    }

    @Test func foldingFollowsTheTokenizerOfTheIndex() throws {
        func found(_ query: String, in text: String) throws -> Bool {
            try #require(SnippetBuilder(query: query, prefixLast: false)).snippet(in: text) != nil
        }
        #expect(try found("kun", in: "Žlutý KŮŇ"))
        #expect(try found("istanbul", in: "İstanbul"))
        #expect(try !found("и", in: "й"))  // accents of other scripts stay, like in SQLite
        #expect(try found("й", in: "Й"))
        #expect(try !found("strasse", in: "Straße"))
        #expect(try found("straße", in: "STRASSE ve Straße"))
    }

    @Test func aWordOnlyInTheTitleOfALongNoteShowsTheTitle() async throws {
        // No heading and no frontmatter: the title is the name of the file and the text does not hold it.
        try env.write("Long/Vzacnytitulek.md", Self.filler)
        try await VaultIndexer(vault: env.vault, index: index).sync()
        let hits = try await index.search("vzacnytitulek")
        let hit = try #require(hits.first { $0.note.path == "Long/Vzacnytitulek.md" })
        #expect(hit.snippet.text == "Vzacnytitulek")
        #expect(hit.snippet.highlights.map { text(hit.snippet, $0) } == ["Vzacnytitulek"])
        let builder = try #require(SnippetBuilder(query: "vzacnytitulek", prefixLast: true))
        #expect(builder.snippet(in: Self.filler) == nil)
    }

    @Test func marksAreTreatedLikeTheTokenizerOfSQLiteDoes() throws {
        func marked(_ query: String, in text: String, prefix: Bool = false) throws -> String? {
            try #require(SnippetBuilder(query: query, prefixLast: prefix)).snippet(in: text)
        }
        // An accent of the set of SQLite is dropped after any letter, also a Cyrillic one.
        #expect(try marked("молоко", in: "Моло\u{301}ко") == "\u{2}Моло\u{301}ко\u{3}")
        #expect(try marked("cafe", in: "cafe\u{301} au lait") == "\u{2}cafe\u{301}\u{3} au lait")
        #expect(try marked("café", in: "cafe\u{301}") != nil)
        // Other marks separate words: Devanagari vowel signs and an enclosing mark.
        #expect(try marked("र", in: "राम") == "\u{2}र\u{3}ाम")
        #expect(try marked("म", in: "राम", prefix: true) == "रा\u{2}म\u{3}")
        #expect(try marked("राम", in: "राम") == "\u{2}राम\u{3}")
        #expect(try marked("b", in: "a\u{20DD}b") == "a\u{20DD}\u{2}b\u{3}")
        // A prefix is compared by scalars, not by characters.
        #expect(try marked("e", in: "e\u{301}", prefix: true) == "\u{2}e\u{301}\u{3}")
    }

    @Test func severalWordsAreLookedForTogether() throws {
        let builder = try #require(SnippetBuilder(query: "alfa beta", prefixLast: false))
        let text = "alfa " + String(repeating: "x ", count: 40) + "alfa beta konec"
        let marked = try #require(builder.snippet(in: text))
        #expect(marked.hasPrefix("…"))
        #expect(marked.contains("\u{2}alfa\u{3} \u{2}beta\u{3}"))
        // Without a window that has both, the first match is shown.
        let single = try #require(builder.snippet(in: "beta " + String(repeating: "x ", count: 40) + "alfa"))
        #expect(single.hasPrefix("\u{2}beta\u{3} x"))
    }

    @Test func theWindowWithTheMostTermsIsChosen() throws {
        func marked(_ query: String, _ text: String) throws -> String {
            let builder = try #require(SnippetBuilder(query: query, prefixLast: false))
            return try #require(builder.snippet(in: text))
        }
        let gap = String(repeating: "x ", count: 30)
        // Both terms at the start: the first window.
        #expect(try marked("a b", "a b " + gap + "a b").hasPrefix("\u{2}a\u{3} \u{2}b\u{3} x"))
        // Two of three first, all three later: the later window.
        #expect(try marked("a b c", "a b " + gap + "a b c " + gap).contains("\u{2}a\u{3} \u{2}b\u{3} \u{2}c\u{3}"))
        // Two and two: the first of them.
        #expect(try marked("a b c", "a b " + gap + "b c " + gap).hasPrefix("\u{2}a\u{3} \u{2}b\u{3} x"))
        // Many matches of one term, then both within a window.
        let many = String(repeating: "a ", count: 50) + gap + "a b"
        #expect(try marked("a b", many).hasSuffix("\u{2}a\u{3} \u{2}b\u{3}"))
    }

    @Test func manyMatchesOfOneTermWithoutTheOtherStayCheap() throws {
        let builder = try #require(SnippetBuilder(query: "alpha beta", prefixLast: false))
        let text = String(repeating: "alpha ", count: 12_000)
        let marked = try #require(builder.snippet(in: text))
        #expect(marked.hasPrefix("\u{2}alpha\u{3}"))
        #expect(marked.count < 300)
    }
}

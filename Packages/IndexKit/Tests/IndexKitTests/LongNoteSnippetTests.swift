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
}

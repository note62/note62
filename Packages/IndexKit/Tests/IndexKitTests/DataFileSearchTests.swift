import Foundation
import GRDB
import Testing
import VaultKit

@testable import IndexKit

/// The content of JSON, YAML, XML and HTML files is found by the full text search (docs/17, #832), and the files
/// give nothing to the index of links, tasks and tags.
@Suite struct DataFileSearchTests {
    let env: TestVault
    let index: VaultIndex
    let indexer: VaultIndexer

    init() async throws {
        env = try TestVault()
        try env.write("Nota.md", "# Nota\n\nJen poznámka #stitek s [[Jina]].\n")
        try env.write("Jina.md", "# Jiná\n")
        try env.write("data/config.json", "{\"server\": \"zelenina\", \"tags\": \"#neni-stitek\", \"x\": \"[[Jina]]\"}")
        try env.write("data/app.yaml", "name: ovoce\nlist:\n  - [ ] neni-ukol\n")
        try env.write("data/app2.yml", "name: houba\n")
        try env.write("web/page.html", "<html><body><p>Brambora</p></body></html>")
        try env.write("web/page2.htm", "<p>Cibule</p>")
        try env.write("feed.xml", "<feed><title>Mrkev</title></feed>")
        index = try env.openIndex()
        indexer = VaultIndexer(vault: env.vault, index: index)
        try await indexer.sync()
    }

    @Test func contentOfEveryTypeIsFound() async throws {
        for (word, path) in [
            ("zelenina", "data/config.json"), ("ovoce", "data/app.yaml"), ("houba", "data/app2.yml"),
            ("brambora", "web/page.html"), ("cibule", "web/page2.htm"), ("mrkev", "feed.xml"),
        ] {
            let hits = try await index.hybridSearch(word)
            #expect(hits.map(\.note.path) == [path], "\(word)")
            #expect(hits.first?.snippet.highlights.isEmpty == false)
        }
        let direct = try await index.searchDataFiles("zelenina")
        #expect(direct.first?.note.title == "config.json")
        // The id of the stand-in is stable.
        #expect(try await index.searchDataFiles("zelenina").first?.note.id == direct.first?.note.id)
    }

    @Test func aFolderLimitsTheSearch() async throws {
        #expect(try await index.hybridSearch("zelenina", folder: "web").isEmpty)
        #expect(try await index.hybridSearch("zelenina", folder: "data").count == 1)
        #expect(try await index.hybridSearch("brambora", folder: "web").count == 1)
    }

    @Test func refusedFilesAreSkipped() async throws {
        let hits = try await index.hybridSearch("zelenina", allowNote: { !$0.hasPrefix("data/") })
        #expect(hits.isEmpty)
    }

    @Test func dataFilesAddNoLinksTasksOrTags() async throws {
        #expect(try await index.count("notes") == 2)
        #expect(try await index.count("tasks") == 0)
        #expect(try await index.count("links") == 1)  // only the one of Nota.md
        let tags = try await index.tags()
        #expect(tags.map(\.name) == ["stitek"])
        #expect(try await index.notes().map(\.path).sorted() == ["Jina.md", "Nota.md"])
        // The text of a file is not found as an attachment text either.
        #expect(try await index.searchAttachments("zelenina").isEmpty)
    }

    @Test func changeIsReindexedAndDeleteForgetsTheText() async throws {
        try env.write("data/config.json", "{\"server\": \"mrkvicka\"}")
        try await indexer.apply([.changed("data/config.json")])
        #expect(try await index.hybridSearch("zelenina").isEmpty)
        #expect(try await index.hybridSearch("mrkvicka").map(\.note.path) == ["data/config.json"])

        try env.remove("data/config.json")
        try await indexer.apply([.changed("data/config.json")])
        #expect(try await index.hybridSearch("mrkvicka").isEmpty)
        #expect(try await index.count("attachment_text") == 5)
    }

    @Test func clearingEnrichmentKeepsTheTextOfDataFiles() async throws {
        try await index.clearEnrichment()
        #expect(try await index.hybridSearch("zelenina").map(\.note.path) == ["data/config.json"])
        #expect(try await index.hasEnrichment() == false)
    }

    @Test func standInIdentitiesDifferByPath() async throws {
        let first = try await index.searchDataFiles("ovoce")
        let second = try await index.searchDataFiles("houba")
        #expect(first.count == 1 && second.count == 1)
        #expect(first.first?.note.id != second.first?.note.id)
    }

    @Test func searchInABigJSONWithARepeatedKeyIsFast() async throws {
        let item = "{\"name\": \"polozka\", \"value\": 1234567},\n"
        let body = "[" + String(repeating: item, count: 1_500_000 / item.utf8.count) + "{\"name\": \"konec\"}]"
        try env.write("big/zaloha.json", body)
        try env.write("small/zaloha.json", "[" + item + "{\"name\": \"konec\"}]")
        try await indexer.sync()
        // The big file is compared with a small one of the same shape, measured in turns in the same run: the speed
        // of the machine and the load of the other suites (CI runs them at once) cancel out, and what is left is
        // whether the time depends on the size of the file (SQLite's `snippet()` takes seconds on 1.5 MB). The best
        // of several runs, because a busy machine slows a single one.
        var bigBest = Double.infinity
        var smallBest = Double.infinity
        var hits: [RankedHit] = []
        for _ in 0..<7 {
            var start = Date()
            hits = try await index.hybridSearch("name", folder: "big")
            bigBest = min(bigBest, Date().timeIntervalSince(start))
            start = Date()
            _ = try await index.hybridSearch("name", folder: "small")
            smallBest = min(smallBest, Date().timeIntervalSince(start))
        }
        #expect(hits.first?.note.path == "big/zaloha.json")
        #expect(hits.first?.snippet.highlights.isEmpty == false)
        #expect(bigBest < smallBest * 20 + 0.05, "big \(bigBest) s, small \(smallBest) s")
    }

    @Test func aFullSyncAfterChangeAndDeleteAgrees() async throws {
        try env.write("data/app.yaml", "name: meloun\n")
        try env.remove("web/page.html")
        try await indexer.sync()
        #expect(try await index.hybridSearch("ovoce").isEmpty)
        #expect(try await index.hybridSearch("brambora").isEmpty)
        #expect(try await index.hybridSearch("meloun").map(\.note.path) == ["data/app.yaml"])
    }

    @Test func aMovedFileIsFoundAtTheNewPath() async throws {
        try env.move("data/app2.yml", "data/novy.yml")
        try await indexer.sync()
        #expect(try await index.hybridSearch("houba").map(\.note.path) == ["data/novy.yml"])
    }

    @Test func tooBigAndNotUTF8FilesAreNotIndexed() async throws {
        let big = String(repeating: "x ", count: VaultIndexer.maxDataFileBytes / 2) + "obrovskeslovo"
        try env.write("data/big.json", big)
        try env.writeData("data/binary.json", Data([0xff, 0xfe, 0xfd, 0x41]))
        try await indexer.sync()
        #expect(try await index.hybridSearch("obrovskeslovo").isEmpty)
        // The files are still known as attachments.
        #expect(try await index.count("attachments") >= 2)
    }

    @Test func otherFilesAreNotReadAndDotFilesAreNotDataFiles() async throws {
        try env.write("notes.txt", "obycejnytext")
        try env.write(".json", "skrytytext")
        try await indexer.sync()
        #expect(try await index.hybridSearch("obycejnytext").isEmpty)
        #expect(try await index.hybridSearch("skrytytext").isEmpty)
    }
}

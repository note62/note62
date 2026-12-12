import Foundation
import IndexKit
import Testing
import VaultKit

@testable import MCPKit

/// `search_notes` in the `semantic` mode (docs/17).
@Suite struct SemanticSearchToolTests {
    @Test func semanticSearchFindsByMeaningAndGivesTheLine() async throws {
        let env = try await Env(embedder: TopicEmbedder())
        // No note says "bicyklu": only the meaning finds the notes about the bike.
        #expect(await env.call("search_notes", ["query": "oprava bicyklu"]).items.isEmpty)
        let result = await env.call("search_notes", ["query": "oprava bicyklu", "mode": "semantic", "limit": 5])
        #expect(!result.isError)
        let first = try #require(result.items.first)
        #expect(
            first["path"]?.stringValue?.hasPrefix("Projects/Kolo/") == true
                || first["path"]?.stringValue?.hasPrefix("Areas/") == true)
        #expect(first["line"]?.intValue ?? 0 >= 1)
        #expect(first["snippet"]?.stringValue?.isEmpty == false)
        // Words that are in the notes still count, with the match in bold.
        let words = await env.call("search_notes", ["query": "servis kola", "mode": "semantic"])
        #expect(words.items.contains { $0["snippet"]?.stringValue?.contains("**") == true })
    }

    @Test func semanticSearchPaginatesAndKeepsHiddenNotesHidden() async throws {
        let env = try await Env(excluded: ["Projects/Kolo"], embedder: TopicEmbedder())
        var collected: [String] = []
        var cursor: String?
        repeat {
            var arguments: [String: JSONValue] = ["query": "oprava bicyklu", "mode": "semantic", "limit": 3]
            if let cursor { arguments["cursor"] = .string(cursor) }
            let page = await env.call("search_notes", arguments)
            #expect(!page.isError && page.items.count <= 3)
            collected += page.paths
            cursor = page.data?["nextCursor"]?.stringValue
        } while cursor != nil && collected.count < 500
        #expect(collected.count > 3)
        #expect(Set(collected).count == collected.count)
        #expect(collected.allSatisfy { !$0.hasPrefix("Projects/Kolo/") })
        let inFolder = await env.call(
            "search_notes", ["query": "zalévat rajčata", "mode": "semantic", "folder": "Projects/Zahrada"])
        #expect(inFolder.paths == ["Projects/Zahrada/Plan.md"])
    }

    @Test func theTextOfAnAttachmentInAnExcludedFolderIsNotFoundOrShown() async throws {
        func prepare(_ root: URL) throws {
            let folder = root.appendingPathComponent("Soukromé", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data([0x89, 0x50]).write(to: folder.appendingPathComponent("smlouva.png"))
            try Data("# Veřejná\n\nPodpis: ![[Soukromé/smlouva.png]]\n".utf8)
                .write(to: root.appendingPathComponent("Verejna.md"))
        }
        let extractor = TableExtractor(texts: ["smlouva.png": "tajnyobsahsmlouvy"])
        let query: [String: JSONValue] = ["query": "tajnyobsahsmlouvy", "mode": "semantic"]
        // Control: without the exclusion the note is found through the text of the picture.
        let open = try await Env(embedder: TopicEmbedder(), extractor: extractor, prepare: prepare)
        let found = await open.call("search_notes", query)
        #expect(found.paths.first == "Verejna.md")  // the others are matches by meaning, which the fake always gives
        #expect(found.items.first?["attachment"]?.stringValue == "Soukromé/smlouva.png")
        // Excluded: neither the text, nor the path of the attachment, nor the note it would lift.
        let hidden = try await Env(
            excluded: ["Soukromé"], embedder: TopicEmbedder(), extractor: extractor, prepare: prepare)
        let result = await hidden.call("search_notes", query)
        #expect(result.items.allSatisfy { $0["attachment"] == nil && $0["path"]?.stringValue != "Verejna.md" })
        #expect(!result.text.contains("smlouva") && !result.text.contains("tajnyobsahsmlouvy"))
    }
}

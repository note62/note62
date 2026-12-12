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
}

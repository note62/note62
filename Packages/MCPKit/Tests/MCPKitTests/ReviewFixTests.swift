import Foundation
import IndexKit
import Testing
import VaultKit

@testable import MCPKit

struct ReviewFixTests {
    @Test func exclusionIgnoresCaseAndUnicodeSpelling() async throws {
        let env = try await Env(excluded: ["Resources"])
        // The macOS volume is case-insensitive, so these spellings open the excluded files.
        #expect(await env.call("read_note", ["path": "resources/Český název s diakritikou.md"]).isError)
        #expect(await env.call("read_note", ["path": "RESOURCES/Český název s diakritikou.md"]).isError)
        let decomposed = "Resources/C\u{30C}esky\u{301} na\u{301}zev s diakritikou.md"
        #expect(await env.call("read_note", ["path": .string(decomposed)]).isError)
        #expect(await env.call("list_notes", ["folder": "resources"]).isError)
        #expect(
            !(await env.call("list_notes", ["recursive": true, "limit": 100])).paths.contains {
                $0.lowercased().hasPrefix("resources/")
            })
    }

    @Test func aHugeCursorIsAnErrorNotACrash() async throws {
        let env = try await Env()
        let cursor: JSONValue = "o9223372036854775807"
        #expect(await env.call("search_notes", ["query": "uvod", "cursor": cursor]).isError)
        #expect(await env.call("list_notes", ["cursor": cursor]).isError)
        #expect(await env.call("search_notes", ["query": "uvod", "cursor": "o1000000000"]).isError == false)
    }

    @Test func aLongerFenceIsNotClosedByAShorterOne() async throws {
        let env = try await Env()
        try env.write(
            "fence.md",
            """
            # Intro
            ````markdown
            ```
            # Fake
            ```
            ````
            tail

            # Next
            """)
        let result = await env.call("read_note", ["path": "fence.md", "heading": "Intro"])
        let text = result.data?["text"]?.stringValue ?? ""
        #expect(text.contains("# Fake"))
        #expect(text.contains("tail"))
        #expect(!text.contains("# Next"))
        // A tilde fence is not closed by backticks, and a closing fence carries no text.
        try env.write("tilde.md", "# A\n~~~\n```\n# Fake\n~~~ not closing\n# Still fake\n~~~\nend\n# B\n")
        let tilde = await env.call("read_note", ["path": "tilde.md", "heading": "A"])
        let section = tilde.data?["text"]?.stringValue ?? ""
        #expect(section.contains("# Still fake") && section.contains("end") && !section.contains("# B"))
    }

    @Test func theIndexFollowsChangesWhileServing() async throws {
        let env = try await Env()
        let indexer = VaultIndexer(vault: env.vault, index: env.index)
        let refresher = keepIndexFresh(indexer, every: .milliseconds(50))
        defer { refresher.cancel() }
        try env.write("Nova.md", "# Nova\nkvetinacek-xyzzy\n")
        var found = false
        for _ in 0..<100 where !found {
            try await Task.sleep(for: .milliseconds(50))
            found = (await env.call("search_notes", ["query": "kvetinacek-xyzzy"])).paths.contains("Nova.md")
        }
        #expect(found)
    }
}

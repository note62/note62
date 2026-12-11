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

    @Test func commentsAndFrontmatterHideHeadingsFromSections() async throws {
        let env = try await Env()
        try env.write(
            "comment.md",
            """
            ---
            # yaml comment
            title: x
            ---
            # Intro
            before
            %% start
            # Hidden
            %%
            inline %% closed %% here
            ```
            %% only text in a fence
            # Fenced
            ```
            middle
            # Next
            """)
        let result = await env.call("read_note", ["path": "comment.md", "heading": "Intro"])
        let text = result.data?["text"]?.stringValue ?? ""
        #expect(
            text.contains("# Hidden") && text.contains("# Fenced") && text.contains("middle")
                && !text.contains("# Next"))
        #expect(await env.call("read_note", ["path": "comment.md", "heading": "yaml comment"]).isError)
        #expect(await env.call("read_note", ["path": "comment.md", "heading": "Hidden"]).isError)
    }

    @Test func searchPagesPastAThousandHitsAndExclusions() async throws {
        let env = try await Env(excluded: ["Many"])
        for number in 0..<1_100 {
            try env.write("Many/n\(number).md", "# n\(number)\nzzquux\n")
        }
        for number in 0..<30 {
            try env.write("Few/f\(number).md", "# f\(number)\nzzquux zzquux zzquux\n")
        }
        try env.write("Late.md", "# Late\nzzquux\n")
        try await env.sync()
        var seen: [String] = []
        var cursor: JSONValue?
        repeat {
            var arguments: [String: JSONValue] = ["query": "zzquux", "limit": 7]
            if let cursor { arguments["cursor"] = cursor }
            let page = await env.call("search_notes", arguments)
            #expect(!page.isError)
            seen += page.paths
            cursor = page.data?["nextCursor"]
        } while cursor != nil
        #expect(seen.count == 31)
        #expect(!seen.contains { $0.hasPrefix("Many/") })

        // Without the exclusion, the hits past the thousandth are reachable too.
        var configuration = env.configuration
        configuration.excludedFolders = []
        let open = MCPServer(info: MCPServerInfo(name: "t", version: "0"), tools: readOnlyNoteTools(configuration))
        var total = 0
        var next: JSONValue?
        repeat {
            var arguments: [String: JSONValue] = ["query": "zzquux", "limit": 100]
            if let next { arguments["cursor"] = next }
            let response = await open.handle(
                line: line([
                    "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                    "params": ["name": "search_notes", "arguments": .object(arguments), "_meta": Env.modernMeta],
                ]))
            let data = parse(response)?["result"]?["structuredContent"]
            total += data?["items"]?.arrayValue?.count ?? 0
            next = data?["nextCursor"]
        } while next != nil
        #expect(total == 1_131)
    }

    @Test func manyDeferredRequestsAreAllAnswered() async throws {
        let input = Pipe()
        let output = Pipe()
        let server = stubServer()
        let transport = StdioTransport(input: input.fileHandleForReading, output: output.fileHandleForWriting)
        let run = Task { await transport.run(server: server) }
        let request: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "stub", "arguments": [:], "_meta": Env.modernMeta],
        ]
        let one = request.serialized() + Data([0x0A])
        for _ in 0..<500 { input.fileHandleForWriting.write(one) }
        try input.fileHandleForWriting.close()
        await run.value
        try output.fileHandleForWriting.close()
        let answers = output.fileHandleForReading.readDataToEndOfFile().split(separator: 0x0A)
        #expect(answers.count == 500)
    }
}

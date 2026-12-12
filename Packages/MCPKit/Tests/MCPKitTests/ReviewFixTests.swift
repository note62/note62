import Foundation
import IndexKit
import Testing
import VaultKit

@testable import MCPKit

@Suite(.timeLimit(.minutes(1)))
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
        // Drain the output while the server runs: 500 answers exceed the pipe buffer (64 KiB on Linux), and a
        // server blocked on a full pipe would never finish (and would hold a thread of the cooperative pool).
        let reader = output.fileHandleForReading
        let drained = Task.detached { reader.readDataToEndOfFile() }
        let request: JSONValue = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": "stub", "arguments": [:], "_meta": Env.modernMeta],
        ]
        let one = request.serialized() + Data([0x0A])
        for _ in 0..<500 { input.fileHandleForWriting.write(one) }
        try input.fileHandleForWriting.close()
        await run.value
        try output.fileHandleForWriting.close()
        let answers = await drained.value.split(separator: 0x0A)
        #expect(answers.count == 500)
    }

    // MARK: Third round

    private func lockOnDisk(_ env: Env, _ path: String) throws {
        let url = env.root.appendingPathComponent(path)
        try FileManager.default.moveItem(at: url, to: URL(fileURLWithPath: url.path + ".n62lock"))
    }

    @Test func aNoteLockedSinceIndexingIsNeverQuotedFromTheIndex() async throws {
        let env = try await Env()
        try env.write("Tgt.md", "# Tgt\ntarget text\n")
        try env.write("Lk.md", "# Tajny titul\nzzsnippetword [[Tgt]]\n- [ ] zzsecrettask #zztag\n")
        try await env.sync()
        #expect((await env.call("search_notes", ["query": "zzsnippetword"])).paths == ["Lk.md"])
        #expect((await env.call("get_backlinks", ["path": "Tgt.md"])).paths == ["Lk.md"])
        #expect((await env.call("list_tasks", ["view": "no-date", "limit": 100])).text.contains("zzsecrettask"))
        #expect((await env.call("list_notes", ["tag": "zztag"])).paths == ["Lk.md"])

        try lockOnDisk(env, "Lk.md")  // the index is not synced yet
        let search = await env.call("search_notes", ["query": "zzsnippetword"])
        #expect(search.paths.isEmpty && !search.text.contains("zzsnippetword"))
        #expect((await env.call("get_backlinks", ["path": "Tgt.md"])).items.isEmpty)
        let tasks = await env.call("list_tasks", ["view": "no-date", "limit": 100])
        #expect(!tasks.text.contains("zzsecrettask"))
        #expect(!(await env.call("list_notes", ["tag": "zztag"])).text.contains("Tajny"))
        #expect((await env.call("read_note", ["path": "Lk.md"])).isError)

        // A deleted note is not quoted either.
        try env.write("Gone.md", "# Gone\nzzgoneword\n")
        try await env.sync()
        try FileManager.default.removeItem(at: env.root.appendingPathComponent("Gone.md"))
        #expect((await env.call("search_notes", ["query": "zzgoneword"])).paths.isEmpty)
    }

    @Test func aLongLineCanBeReadToTheEnd() async throws {
        let env = try await Env()
        let long = String(repeating: "abcdefghij", count: 35)  // 350 characters
        try env.write("long.md", "\(long)\nshort\n")
        var collected = ""
        var line = 1
        var character = 1
        for _ in 0..<20 {
            let result = await env.call(
                "read_note",
                [
                    "path": "long.md", "start_line": .int(line), "start_character": .int(character),
                    "max_characters": 100,
                ])
            #expect(!result.isError)
            let part = result.data?["text"]?.stringValue ?? ""
            let nextLine = result.data?["nextStartLine"]?.intValue
            collected += part + (nextLine == line ? "" : "\n")
            guard let nextLine else { break }
            line = nextLine
            character = result.data?["nextStartCharacter"]?.intValue ?? 1
        }
        #expect(collected == "\(long)\nshort\n")
        #expect(await env.call("read_note", ["path": "long.md", "start_character": 3]).isError)
        #expect(await env.call("read_note", ["path": "long.md", "start_line": 1, "start_character": 999]).isError)
    }

    @Test func theTextIsCutByBytesNotOnlyByCharacters() async throws {
        let env = try await Env()
        try env.write("wide.md", String(repeating: "žlutý kůň ", count: 12_000))
        let result = await env.call("read_note", ["path": "wide.md", "max_characters": 100_000])
        #expect(!result.isError)
        #expect(result.data?["nextStartCharacter"] != nil)
        let size = result.data?.serializedString().utf8.count ?? .max
        #expect(size <= MCPLimits().maxToolOutputBytes)
        // Many short lines are cut by bytes too and can be continued.
        try env.write("lines.md", (0..<30_000).map { "řádek č. \($0)" }.joined(separator: "\n"))
        let lines = await env.call("read_note", ["path": "lines.md", "max_characters": 100_000])
        #expect(!lines.isError && lines.data?["nextStartLine"] != nil)
    }

    @Test func anEmptyNoteHasAConsistentRange() async throws {
        let env = try await Env()
        try env.write("empty.md", "")
        for arguments: [String: JSONValue] in [["path": "empty.md"], ["path": "empty.md", "start_line": 5]] {
            let result = await env.call("read_note", arguments)
            #expect(!result.isError)
            #expect(result.data?["startLine"] == 0 && result.data?["endLine"] == 0)
            #expect(result.data?["text"] == "")
        }
    }

    @Test func hugeNumbersAndBlankLinesDoNotBreakTheProtocol() async throws {
        let env = try await Env()
        let server = env.server
        let huge = await server.handle(
            line: Data(
                (#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"search_notes","#
                    + #""arguments":{"query":"a","limit":1e400},"_meta":{"#
                    + #""io.modelcontextprotocol/protocolVersion":"2026-07-28","#
                    + #""io.modelcontextprotocol/clientCapabilities":{}}}}"#).utf8))
        let parsed = parse(huge)
        #expect(parsed?["id"] == 7)
        #expect(parsed?["result"]?["isError"] == true)
        #expect(parsed?["error"] == nil)
        for blank in ["", "\r", "  \t "] {
            #expect(await server.handle(line: Data(blank.utf8)) == nil)
        }
    }

    @Test func excludedFolderArgumentsAreValidated() throws {
        #expect(try NoteAccess.validatedExclusion("Private/Sub/") == "Private/Sub")
        for bad in ["..", "a/../b", "/etc", "", "/", ".", "a/./b"] {
            #expect(throws: ToolError.self) { try NoteAccess.validatedExclusion(bad) }
        }
    }

    @Test func tagAndFolderFilterMatchesTheFolderLikeWithoutATag() async throws {
        let env = try await Env()
        try env.write("Proj/A.md", "# A\n#zzcase\n")
        try await env.sync()
        // The index finds the folder whatever the case; the tag filter must do the same.
        #expect((await env.call("list_notes", ["folder": "Proj", "tag": "zzcase"])).paths == ["Proj/A.md"])
        #expect((await env.call("list_notes", ["folder": "proj", "tag": "zzcase"])).paths == ["Proj/A.md"])
        #expect(
            (await env.call("list_notes", ["folder": "PROJ", "tag": "zzcase", "recursive": false])).paths == [
                "Proj/A.md"
            ])
    }
}

@Suite(.timeLimit(.minutes(1)))
struct StatelessRequestTests {
    private func request(_ body: JSONValue) -> HTTPRequest {
        HTTPRequest(
            method: "POST", target: "/mcp",
            headers: ["Host": "127.0.0.1:9", "Content-Type": "application/json", "Authorization": "Bearer t"],
            body: body.serialized(), localPort: 9)
    }

    private func call(id: Int) -> JSONValue {
        [
            "jsonrpc": "2.0", "id": .int(id), "method": "tools/call",
            "params": ["name": "stub", "arguments": [:], "_meta": Env.modernMeta],
        ]
    }

    @Test func twoClientsWithTheSameRequestIdDoNotCollideOrCancelEachOther() async throws {
        // No timing: the calls tell when they run (both are registered then), and wait until the test lets them go.
        let (started, startedSignal) = AsyncStream<Void>.makeStream()
        let (release, releaseSignal) = AsyncStream<Void>.makeStream()
        let endpoint = MCPHTTPEndpoint(token: "t") {
            stubServer { _ in
                startedSignal.yield(())
                for await _ in release {}  // ends when the test finishes `release`
                try Task.checkCancellation()
                return ToolOutput(["ok": true])
            }
        }
        async let first = endpoint.handle(request(call(id: 1)))
        async let second = endpoint.handle(request(call(id: 1)))
        var running = 0
        for await _ in started {
            running += 1
            if running == 2 { break }
        }
        // Two running calls have id 1: the cancellation is ambiguous, so it is not delivered to either.
        let cancel = await endpoint.handle(
            request(["jsonrpc": "2.0", "method": "notifications/cancelled", "params": ["requestId": 1]]))
        #expect(cancel.status == 202)
        releaseSignal.finish()
        let (a, b) = await (first, second)
        #expect(a.status == 200)
        #expect(b.status == 200)
        #expect(parse(a.body)?["error"] == nil)
        #expect(parse(b.body)?["error"] == nil)
        #expect(parse(a.body)?["result"]?["isError"] == false)
        #expect(parse(b.body)?["result"]?["isError"] == false)
    }
}

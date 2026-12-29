import Foundation
import Testing
import VaultKit

@testable import MCPKit

@Suite(.timeLimit(.minutes(1)))
// swiftlint:disable:next type_body_length
struct NoteToolsTests {
    // MARK: Listing

    @Test func allToolsAreReadOnlyWithObjectSchemas() async throws {
        let env = try await Env()
        let response = await env.request("tools/list")
        let tools = try #require(response?["result"]?["tools"]?.arrayValue)
        let names = tools.compactMap { $0["name"]?.stringValue }
        #expect(
            names == [
                "search_notes", "read_note", "list_notes", "get_backlinks", "list_tasks", "list_tags", "get_outline",
                "list_recent_notes", "list_favorites", "count_tasks",
                "list_journals", "get_daily_note",
            ])
        for tool in tools {
            #expect(tool["inputSchema"]?["type"] == "object")
            #expect(tool["inputSchema"]?["additionalProperties"] == false)
            #expect(tool["annotations"]?["readOnlyHint"] == true)
            #expect(tool["annotations"]?["destructiveHint"] == false)
            #expect(tool["description"]?.stringValue?.isEmpty == false)
        }
    }

    // MARK: search_notes

    @Test func searchIgnoresDiacriticsAndGivesSnippets() async throws {
        let env = try await Env()
        let result = await env.call("search_notes", ["query": "zlutoucky KUN"])
        #expect(!result.isError)
        #expect(result.paths.contains("Resources/Český název s diakritikou.md"))
        let hit = result.items.first { $0["path"] == "Resources/Český název s diakritikou.md" }
        #expect(hit?["title"] == "Český název s diakritikou")
        #expect(hit?["snippet"]?.stringValue?.contains("**") == true)
    }

    @Test func searchPaginates() async throws {
        let env = try await Env()
        let all = await env.call("search_notes", ["query": "uvod", "limit": 100])
        #expect(all.items.count > 2)
        var collected: [String] = []
        var cursor: String?
        var pages = 0
        repeat {
            var arguments: [String: JSONValue] = ["query": "uvod", "limit": 2]
            if let cursor { arguments["cursor"] = .string(cursor) }
            let page = await env.call("search_notes", arguments)
            #expect(page.items.count <= 2)
            collected += page.paths
            cursor = page.data?["nextCursor"]?.stringValue
            pages += 1
        } while cursor != nil && pages < 50
        #expect(collected == all.paths)
        #expect(pages > 1)
    }

    @Test func searchRejectsBadArguments() async throws {
        let env = try await Env()
        #expect(await env.call("search_notes", [:]).isError)
        #expect(await env.call("search_notes", ["query": "   "]).isError)
        #expect(await env.call("search_notes", ["query": 5]).isError)
        #expect(await env.call("search_notes", ["query": "a", "limit": 0]).isError)
        #expect(await env.call("search_notes", ["query": "a", "limit": 1000]).isError)
        #expect(await env.call("search_notes", ["query": "a", "cursor": "garbage"]).isError)
        #expect(await env.call("search_notes", ["query": "a", "extra": true]).isError)
        // This server has no embedding model: the mode is refused with a message that says why.
        let semantic = await env.call("search_notes", ["query": "a", "mode": "semantic"])
        #expect(semantic.isError)
        #expect(semantic.text.contains("not available") && semantic.text.contains("no embedding model"))
        let unknown = await env.call("search_notes", ["query": "a", "mode": "regex"])
        #expect(unknown.isError)
        #expect(unknown.text.contains("'fulltext' or 'semantic'"))
        // 'fulltext' is the same as no mode.
        let explicit = await env.call("search_notes", ["query": "uvod", "mode": "fulltext"])
        #expect(explicit.paths == (await env.call("search_notes", ["query": "uvod"])).paths)
    }

    @Test func searchInAFolder() async throws {
        let env = try await Env()
        let result = await env.call("search_notes", ["query": "uvod", "folder": "format"])
        #expect(!result.paths.isEmpty)
        #expect(result.paths.allSatisfy { $0.hasPrefix("format/") })
        #expect(await env.call("search_notes", ["query": "uvod", "folder": "../x"]).isError)
    }

    // MARK: read_note

    @Test func readsAWholeNote() async throws {
        let env = try await Env()
        let result = await env.call("read_note", ["path": "Uvod.md"])
        #expect(!result.isError)
        let text = result.data?["text"]?.stringValue ?? ""
        #expect(text.hasPrefix("---\ntitle: Úvod do ukázkového vaultu"))
        #expect(result.data?["title"] == "Úvod do ukázkového vaultu")
        #expect(result.data?["startLine"] == 1)
        #expect(result.data?["truncated"] == false)
        #expect(result.data?["endLine"] == result.data?["totalLines"])
    }

    @Test func readsARangeOfLines() async throws {
        let env = try await Env()
        let result = await env.call("read_note", ["path": "Uvod.md", "start_line": 9, "end_line": 10])
        #expect(result.data?["text"] == "# Úvod\n")
        #expect(result.data?["startLine"] == 9)
        #expect(result.data?["endLine"] == 10)
        #expect(await env.call("read_note", ["path": "Uvod.md", "start_line": 5000]).isError)
        #expect(await env.call("read_note", ["path": "Uvod.md", "start_line": 5, "end_line": 2]).isError)
        #expect(await env.call("read_note", ["path": "Uvod.md", "start_line": 0]).isError)
    }

    @Test func readsASectionByHeading() async throws {
        let env = try await Env()
        let result = await env.call("read_note", ["path": "Uvod.md", "heading": "rozcestník"])
        #expect(!result.isError)
        let text = result.data?["text"]?.stringValue ?? ""
        #expect(text.hasPrefix("## Rozcestník"))
        #expect(text.contains("[[Frontmatter]]"))
        #expect(!text.contains("Nadpisy všech úrovní"))
        #expect(result.data?["heading"] == "Rozcestník")
        // A section ends only at a heading of the same or a higher level.
        let nested = await env.call("read_note", ["path": "Uvod.md", "heading": "## Nadpisy všech úrovní"])
        #expect(nested.data?["text"]?.stringValue?.contains("### Třetí úroveň") == true)
        #expect(await env.call("read_note", ["path": "Uvod.md", "heading": "Neexistuje"]).isError)
        #expect(await env.call("read_note", ["path": "Uvod.md", "heading": "x", "start_line": 1]).isError)
    }

    @Test func aLongNoteIsCutAndCanBeContinued() async throws {
        let env = try await Env()
        let whole = await env.call("read_note", ["path": "Uvod.md"])
        var collected = ""
        var start = 1
        var rounds = 0
        while rounds < 100 {
            let part = await env.call(
                "read_note", ["path": "Uvod.md", "start_line": .int(start), "max_characters": 200])
            #expect(!part.isError)
            let text = part.data?["text"]?.stringValue ?? ""
            #expect(text.count <= 200)
            collected += text + "\n"
            rounds += 1
            guard let next = part.data?["nextStartLine"]?.intValue else { break }
            #expect(part.data?["truncated"] == true)
            start = next
        }
        #expect(rounds > 2)
        #expect(collected == (whole.data?["text"]?.stringValue ?? "") + "\n")
    }

    @Test func aSingleHugeLineIsCutToTheBudget() async throws {
        let env = try await Env()
        try env.write("huge.md", String(repeating: "žluťoučký ", count: 2000) + "\n\nkonec\n")
        let result = await env.call("read_note", ["path": "huge.md", "max_characters": 100])
        #expect(result.data?["text"]?.stringValue?.count == 100)
        #expect(result.data?["lastLineCut"] == true)
        #expect(result.data?["nextStartLine"] == 1)
        #expect(result.data?["nextStartCharacter"] == 101)
    }

    @Test func readNormalizesLineEndings() async throws {
        let env = try await Env()
        let result = await env.call("read_note", ["path": "format/CRLF.md"])
        #expect(!result.isError)
        #expect(result.data?["text"]?.stringValue?.contains("\r") == false)
    }

    @Test func readRefusesWhatIsNotANoteInTheVault() async throws {
        let env = try await Env()
        for path in [
            "../outside.md", "/etc/passwd", ".note62/vault.json", ".trash/x.md", "nope.md", "attachments", "",
            "Uvod.md/..", "./Uvod.md",
        ] {
            let result = await env.call("read_note", ["path": .string(path)])
            #expect(result.isError, "\(path)")
        }
        let notNote = await env.call("read_note", ["path": "attachments/Nepouzita-2026-10-01-0800.png"])
        #expect(notNote.isError)
        #expect(await env.call("read_note", [:]).isError)
        #expect(await env.call("read_note", ["path": "Uvod.md", "max_characters": 10_000_000]).isError)
    }

    @Test func readDoesNotFollowSymbolicLinks() async throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("secret-\(UUID().uuidString).md")
        try Data("TAJNE-HESLO".utf8).write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let env = try await Env { root in
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("odkaz.md"), withDestinationURL: outside)
        }
        let result = await env.call("read_note", ["path": "odkaz.md"])
        #expect(result.isError)
        #expect(!result.text.contains("TAJNE"))
        let listing = await env.call("list_notes", ["recursive": true, "limit": 100])
        #expect(!listing.paths.contains("odkaz.md"))
    }

    @Test func readDoesNotFollowASymbolicLinkInThePath() async throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("# Tajne\n\nTAJNE-HESLO\n".utf8).write(to: outside.appendingPathComponent("secret.md"))
        defer { try? FileManager.default.removeItem(at: outside) }
        let env = try await Env { root in
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("odkaz"), withDestinationURL: outside)
        }
        for path in ["odkaz/secret.md", "format/../odkaz/secret.md", "odkaz"] {
            let result = await env.call("read_note", ["path": .string(path)])
            #expect(result.isError, "\(path)")
            #expect(!result.text.contains("TAJNE"))
        }
        let listing = await env.call("list_notes", ["recursive": true, "limit": 100])
        #expect(!listing.paths.contains { $0.hasPrefix("odkaz") })
        let folder = await env.call("list_notes", ["folder": "odkaz"])
        #expect(folder.isError)
        #expect(!(await env.call("search_notes", ["query": "TAJNE-HESLO"])).paths.contains { $0.contains("secret") })
    }

    @Test func aBigFileIsNotRead() async throws {
        let env = try await Env()
        try env.write("big.md", String(repeating: "a", count: 2000))
        var configuration = env.configuration
        configuration.maxFileBytes = 1000
        let server = MCPServer(
            info: MCPServerInfo(name: "t", version: "0"), tools: readOnlyNoteTools(configuration))
        let response = await server.handle(
            line: line([
                "jsonrpc": "2.0", "id": 1, "method": "tools/call",
                "params": ["name": "read_note", "arguments": ["path": "big.md"], "_meta": Env.modernMeta],
            ]))
        #expect(parse(response)?["result"]?["isError"] == true)
    }

    // MARK: Locked and hidden notes

    private static let lockedPayload = """
        N62LOCK 1
        {"alg":"AES-256-GCM","kid":"k","wrap":"HPKE-X25519","encKey":"AA==","nonce":"AA=="}
        c2VrcmV0bmlzbG92b0FsZm9ibGl0
        """

    @Test func lockedNotesAreListedByNameAndNeverRead() async throws {
        let env = try await Env { root in
            try Data(Self.lockedPayload.utf8).write(to: root.appendingPathComponent("Hesla k Wi-Fi.md.n62lock"))
        }
        let listing = await env.call("list_notes", ["limit": 100])
        let locked = listing.items.first { $0["path"] == "Hesla k Wi-Fi.md.n62lock" }
        #expect(locked?["type"] == "locked")
        #expect(locked?["title"] == nil)

        let read = await env.call("read_note", ["path": "Hesla k Wi-Fi.md.n62lock"])
        #expect(read.isError)
        #expect(read.text.contains("locked"))
        #expect(!read.text.contains("c2Vr"))
        // Not even the path of the plain name is a way in.
        #expect(await env.call("read_note", ["path": "Hesla k Wi-Fi.md"]).isError)

        let backlinks = await env.call("get_backlinks", ["path": "Hesla k Wi-Fi.md.n62lock"])
        #expect(backlinks.isError)
        #expect(backlinks.text.contains("locked"))
        let search = await env.call("search_notes", ["query": "Hesla Wi-Fi"])
        #expect(!search.paths.contains { $0.contains("n62lock") })
    }

    @Test func lockedPayloadUnderMdExtensionIsNotReturned() async throws {
        let env = try await Env { root in
            try Data(Self.lockedPayload.utf8).write(to: root.appendingPathComponent("podvrzeno.md"))
        }
        let read = await env.call("read_note", ["path": "podvrzeno.md"])
        #expect(read.isError)
        #expect(read.text.contains("locked"))
    }

    @Test func excludedFoldersAreInvisibleEverywhere() async throws {
        let env = try await Env(excluded: ["Resources", "tasks"]) { root in
            try Data(Self.lockedPayload.utf8).write(
                to: root.appendingPathComponent("Resources/Tajne.md.n62lock"))
        }
        // Search
        let search = await env.call("search_notes", ["query": "zlutoucky kun"])
        #expect(!search.paths.contains { $0.hasPrefix("Resources/") })
        // Read looks like a missing note, also with another spelling of the folder.
        let read = await env.call("read_note", ["path": "Resources/Český název s diakritikou.md"])
        #expect(read.isError)
        #expect(read.text.contains("not found"))
        #expect(await env.call("read_note", ["path": "Resources//Verze 1.2 návrhu.md"]).isError)
        #expect(await env.call("read_note", ["path": "Resources/Tajne.md.n62lock"]).text.contains("not found"))
        // Listing
        let root = await env.call("list_notes", ["limit": 100])
        #expect(!root.items.contains { $0["path"] == "Resources" || $0["path"] == "tasks" })
        #expect(await env.call("list_notes", ["folder": "Resources"]).isError)
        let all = await env.call("list_notes", ["recursive": true, "limit": 100])
        #expect(!all.paths.contains { $0.hasPrefix("Resources/") || $0.hasPrefix("tasks/") })
        // Tasks, tags and backlinks
        let tasks = await env.call("list_tasks", ["view": "overdue", "today": "2026-12-10", "limit": 100])
        #expect(tasks.paths.allSatisfy { !$0.hasPrefix("tasks/") })
        #expect(tasks.items.isEmpty || !tasks.paths.isEmpty)
        let backlinks = await env.call("get_backlinks", ["path": "Resources/Verze 1.2 návrhu.md"])
        #expect(backlinks.isError)
        // Links from a visible note to a hidden one do not leak the hidden note's backlinks, and links from
        // hidden notes are not reported for visible ones.
        let toStav = await env.call("get_backlinks", ["path": "tasks/Stavy.md"])
        #expect(toStav.isError)
    }

    @Test func ignoredPathsAreInvisible() async throws {
        let env = try await Env(ignore: IgnoreRules(patterns: ["Areas/"]))
        #expect(await env.call("read_note", ["path": "Areas/Sport.md"]).isError)
        let all = await env.call("list_notes", ["recursive": true, "limit": 100])
        #expect(!all.paths.contains { $0.hasPrefix("Areas/") })
        #expect(!(await env.call("search_notes", ["query": "sport"])).paths.contains { $0.hasPrefix("Areas/") })
    }

    // MARK: list_notes

    @Test func listsAFolder() async throws {
        let env = try await Env()
        let root = await env.call("list_notes", ["limit": 100])
        #expect(root.items.contains { $0["type"] == "folder" && $0["path"] == "format" })
        let uvod = root.items.first { $0["path"] == "Uvod.md" }
        #expect(uvod?["type"] == "note")
        #expect(uvod?["title"] == "Úvod do ukázkového vaultu")
        #expect(!root.paths.contains { $0.contains("/") })

        let format = await env.call("list_notes", ["folder": "format/", "limit": 100])
        #expect(format.paths.contains("format/Odkazy.md"))
        #expect(format.paths.allSatisfy { $0.hasPrefix("format/") })
        #expect(await env.call("list_notes", ["folder": "neexistuje"]).isError)
        #expect(await env.call("list_notes", ["folder": ".."]).isError)

        let recursive = await env.call("list_notes", ["recursive": true, "limit": 100])
        #expect(recursive.paths.contains("Projects/Prehled projektu.md"))
        #expect(!recursive.items.contains { $0["type"] == "folder" })
    }

    @Test func listsAFolderInPages() async throws {
        let env = try await Env()
        let all = await env.call("list_notes", ["recursive": true, "limit": 100])
        var collected: [String] = []
        var cursor: String?
        repeat {
            var arguments: [String: JSONValue] = ["recursive": true, "limit": 7]
            if let cursor { arguments["cursor"] = .string(cursor) }
            let page = await env.call("list_notes", arguments)
            collected += page.paths
            cursor = page.data?["nextCursor"]?.stringValue
        } while cursor != nil
        #expect(collected == all.paths)
    }

    @Test func filtersByTagAndFrontmatter() async throws {
        let env = try await Env()
        let tagged = await env.call("list_notes", ["tag": "#uvod"])
        #expect(tagged.paths == ["Uvod.md"])
        let typed = await env.call("list_notes", ["frontmatter_key": "type", "frontmatter_value": "index"])
        #expect(typed.paths.contains("Uvod.md"))
        let listValue = await env.call("list_notes", ["frontmatter_key": "tags", "frontmatter_value": "vzorek"])
        #expect(listValue.paths.contains("Uvod.md"))
        let existence = await env.call("list_notes", ["frontmatter_key": "aliases", "limit": 100])
        #expect(existence.paths.contains("Uvod.md"))
        let none = await env.call("list_notes", ["tag": "uvod", "frontmatter_key": "type", "frontmatter_value": "nic"])
        #expect(none.items.isEmpty)
        #expect(await env.call("list_notes", ["frontmatter_value": "x"]).isError)
        let inFolder = await env.call("list_notes", ["tag": "uvod", "folder": "format"])
        #expect(inFolder.items.isEmpty)
    }

    // MARK: get_backlinks

    @Test func findsBacklinks() async throws {
        let env = try await Env()
        let result = await env.call("get_backlinks", ["path": "format/Frontmatter.md"])
        #expect(!result.isError)
        let fromUvod = result.items.first { $0["path"] == "Uvod.md" }
        #expect(fromUvod?["kind"] == "wikilink")
        #expect(fromUvod?["link"] == "Frontmatter")
        #expect((fromUvod?["line"]?.intValue ?? 0) > 1)
        #expect(await env.call("get_backlinks", ["path": "nope.md"]).isError)
        #expect(await env.call("get_backlinks", [:]).isError)
    }

    // MARK: list_tasks

    @Test func listsTasksOfAView() async throws {
        let env = try await Env()
        let overdue = await env.call("list_tasks", ["view": "overdue", "today": "2026-12-10", "limit": 100])
        #expect(!overdue.isError)
        #expect(!overdue.items.isEmpty)
        #expect(overdue.data?["today"] == "2026-12-10")
        for task in overdue.items {
            #expect(task["group"]?.stringValue?.isEmpty == false)
            #expect((task["due"]?.stringValue ?? "9999") < "2026-12-10")
            #expect((task["line"]?.intValue ?? 0) >= 1)
            #expect(task["id"]?.stringValue?.isEmpty == false)
        }
        let high = await env.call(
            "list_tasks", ["view": "upcoming", "today": "2026-12-10", "priority": "high", "limit": 100])
        #expect(high.items.allSatisfy { $0["priority"] == "high" })
        let folder = await env.call(
            "list_tasks", ["view": "no-date", "folder": "tasks", "limit": 100])
        #expect(folder.paths.allSatisfy { $0.hasPrefix("tasks/") })
        let done = await env.call("list_tasks", ["view": "done", "today": "2026-12-10", "limit": 100])
        #expect(done.items.allSatisfy { $0["state"] == "done" })
    }

    @Test func tasksPaginate() async throws {
        let env = try await Env()
        let all = await env.call("list_tasks", ["view": "no-date", "limit": 100])
        #expect(all.items.count > 3)
        let first = await env.call("list_tasks", ["view": "no-date", "limit": 3])
        #expect(first.items.count == 3)
        let cursor = try #require(first.data?["nextCursor"]?.stringValue)
        let second = await env.call("list_tasks", ["view": "no-date", "limit": 3, "cursor": .string(cursor)])
        let ids = (first.items + second.items).compactMap { $0["id"]?.stringValue }
        #expect(ids == all.items.prefix(6).compactMap { $0["id"]?.stringValue })
    }

    @Test func taskArgumentsAreValidated() async throws {
        let env = try await Env()
        #expect(await env.call("list_tasks", ["view": "bogus"]).isError)
        #expect(await env.call("list_tasks", ["view": "tag"]).isError)
        #expect(await env.call("list_tasks", ["today": "2026-13-45"]).isError)
        #expect(await env.call("list_tasks", ["priority": "urgent"]).isError)
        #expect(await env.call("list_tasks", ["include": ["open"]]).isError)
        let tagged = await env.call("list_tasks", ["view": "tag", "tag": "#kolo", "today": "2026-12-10"])
        #expect(!tagged.isError)
    }

    // MARK: list_tags

    @Test func listsTags() async throws {
        let env = try await Env()
        let tags = await env.call("list_tags", ["limit": 100])
        #expect(!tags.isError)
        let uvod = tags.items.first { $0["tag"] == "uvod" }
        #expect(uvod?["noteCount"] == 1)
        let prefix = await env.call("list_tags", ["prefix": "#UV"])
        #expect(prefix.items.compactMap { $0["tag"]?.stringValue } == ["uvod"])
    }

    @Test func tagsOfExcludedNotesAreNotCounted() async throws {
        let env = try await Env(excluded: ["Uvod.md"])
        let tags = await env.call("list_tags", ["limit": 100])
        #expect(!tags.items.contains { $0["tag"] == "uvod" })
        #expect(!(await env.call("search_notes", ["query": "uvod"])).paths.contains("Uvod.md"))
    }

    // MARK: Limits

    @Test func aTooLargeResultAsksForLess() async throws {
        var limits = MCPLimits()
        limits.maxToolOutputBytes = 500
        let env = try await Env(limits: limits)
        let result = await env.call("list_notes", ["recursive": true, "limit": 100])
        #expect(result.isError)
        #expect(result.text.contains("Ask for less"))
    }

    @Test func unicodeSurvivesTheRoundTrip() async throws {
        let env = try await Env()
        try env.write("emoji 🚀.md", "# Raketa 🚀\n\nŽluťoučký kůň úpěl ďábelské ódy. 日本語のテキスト\n")
        try await env.sync()
        let search = await env.call("search_notes", ["query": "日本語のテキスト"])
        #expect(search.paths.contains("emoji 🚀.md"))
        let read = await env.call("read_note", ["path": "emoji 🚀.md"])
        #expect(read.data?["text"]?.stringValue?.contains("Žluťoučký kůň úpěl ďábelské ódy. 日本語のテキスト") == true)
        // The serialized text is one line.
        let text = read.text
        #expect(!text.contains("\n"))
    }
}

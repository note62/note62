import Foundation
import Testing
import VaultKit

@testable import AgentKit

private let files = [
    "Plan.md": "# Plan\n\nLine two\nLine three\nLine four\n\n- [ ] Write the report @2020-01-01 #work\n",
    "Notes/Idea.md": "# Idea\n\nThe zebra crosses the road.\n",
    "Secret/Diary.md": "# Diary\n\nThe zebra is secret here.\n",
    "Locked.md.n62lock": "N62LOCK 1\n{}\nAAAA\n",
    "Fake.md": "N62LOCK 1\n{}\nAAAA\n",
    "Ignored/Hidden.md": "# Hidden\n\nThe zebra in an ignored folder.\n",
    "Big.md": String(repeating: "x", count: 300) + "\n",
]

private func env() async throws -> Env {
    try await Env(files: files, excluded: ["Secret"], ignore: IgnoreRules(patterns: ["Ignored"]))
}

@Suite("Tools: reading")
struct ReadToolsTests {
    @Test func readNoteReturnsTextAndRanges() async throws {
        let env = try await env()
        let whole = await env.call("read_note", ["path": "Plan.md"])
        let range = await env.call("read_note", ["path": "Plan.md", "start_line": 3, "end_line": 4])

        #expect(!whole.isError)
        let all = try #require(JSONValue.parse(Data(whole.text.utf8)))
        #expect(all["totalLines"]?.intValue == 7)
        #expect(all["text"]?.stringValue?.hasPrefix("# Plan\n\nLine two") == true)
        let part = try #require(JSONValue.parse(Data(range.text.utf8)))
        #expect(part["text"]?.stringValue == "Line two\nLine three")
        #expect(part["startLine"]?.intValue == 3)
        #expect(part["endLine"]?.intValue == 4)
    }

    @Test func readNoteCutsLongTextAndSaysWhereToContinue() async throws {
        let env = try await env()
        let result = await env.call("read_note", ["path": "Plan.md", "max_characters": 20])
        let json = try #require(JSONValue.parse(Data(result.text.utf8)))
        #expect(json["truncated"]?.boolValue == true)
        #expect(json["nextStartLine"]?.intValue == json["endLine"]!.intValue! + 1)
    }

    @Test func excludedFoldersMatchRegardlessOfCase() async throws {
        let env = try await env()
        // A case-insensitive volume opens `secret/Diary.md` as `Secret/Diary.md`.
        #expect(env.configuration.access.isHidden("secret/Diary.md"))
        #expect(env.configuration.access.isHidden("SECRET/sub/x.md"))
        #expect(!env.configuration.access.canUse("secret/Diary.md"))
        #expect(!env.configuration.access.isHidden("Secrets/Diary.md"))
        let result = await env.call("read_note", ["path": "secret/Diary.md"])
        #expect(result.isError)
        #expect(!result.text.contains("zebra"))
    }

    @Test func aLongLineIsReadInPiecesWithoutLosingText() async throws {
        let env = try await env()
        var collected = ""
        var offset = 0
        var pieces = 0
        while true {
            var input: [String: JSONValue] = ["path": "Big.md", "max_characters": 100]
            if offset > 0 { input["start_character"] = .int(offset) }
            let result = await env.call("read_note", .object(input))
            #expect(!result.isError)
            let json = try #require(JSONValue.parse(Data(result.text.utf8)))
            collected += json["text"]?.stringValue ?? ""
            pieces += 1
            guard json["truncated"]?.boolValue == true else { break }
            #expect(json["nextStartLine"]?.intValue == 1)
            offset = try #require(json["nextStartCharacter"]?.intValue)
            #expect(pieces < 10)
        }
        #expect(collected == String(repeating: "x", count: 300))
        #expect(pieces == 3)
    }

    @Test func aSingleShortLineIsNotReportedAsTruncated() async throws {
        let env = try await Env(files: ["One.md": String(repeating: "y", count: 50)])
        let result = await env.call("read_note", ["path": "One.md", "max_characters": 50])
        let json = try #require(JSONValue.parse(Data(result.text.utf8)))
        #expect(json["truncated"]?.boolValue == false)
        #expect(json["text"]?.stringValue == String(repeating: "y", count: 50))
    }

    @Test func aLockedPayloadBehindAByteOrderMarkIsNotRead() async throws {
        let env = try await Env(files: ["Bom.md": "\u{FEFF}N62LOCK 1\n{}\nAAAA\n"])
        let result = await env.call("read_note", ["path": "Bom.md"])
        #expect(result.isError && result.text.contains("locked"))
    }

    @Test func lockedExcludedIgnoredAndInvalidPathsAreNotReadable() async throws {
        let env = try await env()
        let locked = await env.call("read_note", ["path": "Locked.md.n62lock"])
        let fake = await env.call("read_note", ["path": "Fake.md"])
        #expect(locked.isError && locked.text.contains("locked"))
        #expect(fake.isError && fake.text.contains("locked"))
        for path in [
            "Secret/Diary.md", "Ignored/Hidden.md", "Missing.md", "../x.md", ".note62/vault.json", "Notes", "",
        ] {
            let result = await env.call("read_note", ["path": .string(path)])
            #expect(result.isError, "\(path) must not be readable")
            #expect(!result.text.contains("zebra"))
        }
    }

    @Test func oversizedNoteIsNotRead() async throws {
        let env = try await env()
        var configuration = env.configuration
        configuration.maxFileBytes = 100
        let tool = vaultTools(configuration).first { $0.spec.name == "read_note" }!
        await #expect(throws: ToolError("The note is larger than 100 bytes and is not read.")) {
            _ = try await tool.run(["path": "Big.md"])
        }
    }

    @Test func symlinkInThePathIsNotFollowed() async throws {
        let env = try await env()
        try FileManager.default.createSymbolicLink(
            at: env.root.appendingPathComponent("Link"), withDestinationURL: env.root.appendingPathComponent("Secret"))
        let result = await env.call("read_note", ["path": "Link/Diary.md"])
        #expect(result.isError)
        #expect(!result.text.contains("zebra"))
    }

    @Test func unknownAndMistypedArgumentsAreErrors() async throws {
        let env = try await env()
        #expect(await env.call("read_note", ["path": "Plan.md", "bogus": 1]).isError)
        #expect(await env.call("read_note", ["path": 5]).isError)
        #expect(await env.call("read_note", "text").isError)
        #expect(await env.call("read_note", ["path": "Plan.md", "start_line": 99]).isError)
    }

    @Test func searchFindsVisibleNotesOnly() async throws {
        let env = try await env()
        let result = await env.call("search_notes", ["query": "zebra"])
        let json = try #require(JSONValue.parse(Data(result.text.utf8)))
        let paths = json["results"]?.arrayValue?.compactMap { $0["path"]?.stringValue }
        #expect(paths == ["Notes/Idea.md"])
        #expect(result.text.contains("**zebra**"))
        #expect(!result.text.contains("secret"))
    }

    @Test func searchAndTasksDoNotServeCachedTextOfANoteThatIsGone() async throws {
        let env = try await env()
        // The note was locked (or deleted) and the indexer has not caught up yet.
        try FileManager.default.removeItem(at: env.root.appendingPathComponent("Notes/Idea.md"))
        try FileManager.default.removeItem(at: env.root.appendingPathComponent("Plan.md"))
        let search = await env.call("search_notes", ["query": "zebra"])
        #expect(JSONValue.parse(Data(search.text.utf8))?["results"]?.arrayValue?.isEmpty == true)
        let tasks = await env.call("list_tasks", ["view": "overdue"])
        #expect(JSONValue.parse(Data(tasks.text.utf8))?["tasks"]?.arrayValue?.isEmpty == true)
        #expect(!tasks.text.contains("report"))
    }

    @Test(arguments: ["N62LOCK 1\n{}\nAAAA\n", "\u{FEFF}N62LOCK 1\n{}\nAAAA\n"])
    func searchAndTasksDoNotServeCachedTextOfANoteOverwrittenWithALockedPayload(payload: String) async throws {
        let env = try await env()
        // The note was locked in place (same name, locked content); the index still holds the readable text.
        try payload.write(to: env.root.appendingPathComponent("Notes/Idea.md"), atomically: true, encoding: .utf8)
        try payload.write(to: env.root.appendingPathComponent("Plan.md"), atomically: true, encoding: .utf8)
        let search = await env.call("search_notes", ["query": "zebra"])
        #expect(JSONValue.parse(Data(search.text.utf8))?["results"]?.arrayValue?.isEmpty == true)
        #expect(!search.text.contains("zebra crosses"))
        let tasks = await env.call("list_tasks", ["view": "overdue"])
        #expect(JSONValue.parse(Data(tasks.text.utf8))?["tasks"]?.arrayValue?.isEmpty == true)
        #expect(!tasks.text.contains("report"))
    }

    @Test func aNoteWithALockedTwinIsNotServedFromTheIndex() async throws {
        let env = try await env()
        try env.write("Notes/Idea.md.n62lock", "N62LOCK 1\n{}\nAAAA\n")
        let search = await env.call("search_notes", ["query": "zebra"])
        #expect(JSONValue.parse(Data(search.text.utf8))?["results"]?.arrayValue?.isEmpty == true)
    }

    @Test func searchInAHiddenFolderFindsNothing() async throws {
        let env = try await env()
        let result = await env.call("search_notes", ["query": "zebra", "folder": "Secret"])
        #expect(!result.isError)
        #expect(JSONValue.parse(Data(result.text.utf8))?["results"]?.arrayValue?.isEmpty == true)
    }

    @Test func searchFillsThePageAfterHiddenHitsAreRemoved() async throws {
        var many: [String: String] = [:]
        for number in 0..<12 { many["Secret/S\(number).md"] = "# S\(number)\n\nzebra zebra zebra\n" }
        many["Open.md"] = "# Open\n\nzebra\n"
        let env = try await Env(files: many, excluded: ["Secret"])
        let result = await env.call("search_notes", ["query": "zebra", "limit": 1])
        #expect(result.text.contains("Open.md"))
    }

    @Test func searchGoesPastTheFirstFiveHundredHiddenHits() async throws {
        var many: [String: String] = [:]
        for number in 0..<520 { many["Secret/S\(number).md"] = "# S\(number)\n\nzebra zebra zebra zebra\n" }
        many["Open.md"] = "# Open\n\nzebra\n"
        let env = try await Env(files: many, excluded: ["Secret"])
        let result = await env.call("search_notes", ["query": "zebra", "limit": 1])
        #expect(result.text.contains("Open.md"))
    }

    @Test func resultsOfSeveralPagesListANoteOnce() {
        var seen: Set<String> = []
        let first = firstOccurrences(["a.md", "b.md", "a.md"], of: { $0 }, seen: &seen)
        let second = firstOccurrences(["b.md", "c.md"], of: { $0 }, seen: &seen)
        #expect(first == ["a.md", "b.md"])
        #expect(second == ["c.md"])
    }

    @Test func listTasksUsesTheViewsAndSkipsHiddenNotes() async throws {
        var more = files
        more["Secret/Tasks.md"] = "- [ ] Secret task @2020-01-01\n"
        let env = try await Env(files: more, excluded: ["Secret"])
        let result = await env.call("list_tasks", ["view": "overdue"])
        let json = try #require(JSONValue.parse(Data(result.text.utf8)))
        let tasks = try #require(json["tasks"]?.arrayValue)
        #expect(tasks.count == 1)
        #expect(tasks.first?["path"]?.stringValue == "Plan.md")
        #expect(tasks.first?["text"]?.stringValue == "Write the report")
        #expect(tasks.first?["line"]?.intValue == 7)
        #expect(!result.text.contains("Secret task"))
        #expect(await env.call("list_tasks", ["view": "tag"]).isError)
        #expect(await env.call("list_tasks", ["view": "nonsense"]).isError)
    }

    @Test func listTasksOffersTheArchiveOnlyForAFolderInIt() async throws {
        var more = files
        more["Archive/Old.md"] = "- [ ] Archived task @2020-01-01\n"
        let env = try await Env(files: more)
        try env.vault.setFolderRole(.archive, to: "Archive")
        let texts: ([String: JSONValue]) async throws -> [String] = { input in
            let result = await env.call("list_tasks", .object(input))
            let json = try #require(JSONValue.parse(Data(result.text.utf8)))
            return (json["tasks"]?.arrayValue ?? []).compactMap { $0["text"]?.stringValue }.sorted()
        }
        #expect(try await texts(["view": "overdue"]) == ["Write the report"])
        #expect(try await texts(["view": "overdue", "folder": "Archive"]) == ["Archived task"])
    }

    @Test func theModelSeesTheFiveTools() async throws {
        let env = try await env()
        #expect(
            env.tools.map(\.spec.name) == ["read_note", "search_notes", "list_tasks", "propose_edit", "create_note"])
        for tool in env.tools { #expect(tool.spec.inputSchema["type"]?.stringValue == "object") }
    }
}

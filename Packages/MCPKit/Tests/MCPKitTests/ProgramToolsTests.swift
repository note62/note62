import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// The writing tools over the vault of ``OverviewEnv``, whose daily notes are in `Daily`.
struct ProgramEnv {
    let overview: OverviewEnv
    let audit = MemoryAudit()
    let tools: [String: MCPTool]
    var root: URL { overview.env.root }

    init(
        mayAddToJournals: Bool = false, writes: Bool = true, proposals: Bool = false, dailyFolder: String = "Daily",
        excluded: [String] = [],
        configure: (inout NoteWriteConfiguration) -> Void = { _ in }
    ) async throws {
        var overview = try await OverviewEnv(mayAddToJournals: mayAddToJournals)
        overview.configuration.excludedFolders += excluded
        self.overview = overview
        let vault = overview.env.vault
        try FileManager.default.createDirectory(
            at: vault.rootURL.appendingPathComponent(dailyFolder), withIntermediateDirectories: true)
        try vault.setFolderRole(.journal, to: dailyFolder)
        var configuration = NoteWriteConfiguration(
            notes: overview.configuration, history: MemoryHistory(), audit: audit)
        configuration.assignsStableIDs = true
        configuration.quickNoteName = "Scratchpad.md"
        configure(&configuration)
        let actor = WriteActor(name: "program", proposalsOnly: proposals)
        let reading = readOnlyNoteTools(overview.configuration)
        let writing = noteWriteTools(configuration, actor: actor) + habitWriteTools(configuration, actor: actor)
        tools = Dictionary((reading + (writes ? writing : [])).map { ($0.name, $0) }) { $1 }
    }

    func call(_ name: String, _ arguments: [String: JSONValue] = [:]) async throws -> ToolOutput {
        try await #require(tools[name]).handler(ToolArguments(arguments))
    }

    func failure(_ name: String, _ arguments: [String: JSONValue] = [:]) async throws -> String {
        let error = await #expect(throws: ToolError.self) { try await call(name, arguments) }
        return error?.message ?? ""
    }

    func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func files(in folder: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path).sorted()
    }
}

@Suite(.timeLimit(.minutes(1)))
struct ProgramToolsTests {
    // MARK: get_daily_note

    @Test func withoutWritingTheDailyNoteOnlySaysWhetherItIsThere() async throws {
        let env = try await ProgramEnv(writes: false)
        let missing = try await env.call("get_daily_note", ["max_characters": 1])
        #expect(missing.structured == ["path": "Daily/2026-12-10.md", "exists": false])
        #expect(try await env.failure("get_daily_note", ["create": true]).contains("write permission"))
        #expect(try env.files(in: "Daily").isEmpty)

        // A note without an ID stays without it.
        try env.overview.env.write("Daily/2026-12-10.md", "# Day\n")
        #expect(try await env.call("get_daily_note").structured == ["path": "Daily/2026-12-10.md", "exists": true])
        #expect(try env.text("Daily/2026-12-10.md") == "# Day\n")

        try env.overview.env.write("Daily/2026-12-11.md", "---\nid: \(OverviewEnv.planID)\n---\n# Day\n")
        let next = try await env.call("get_daily_note", ["date": "2026-12-11"])
        #expect(next.structured["link"]?.stringValue?.contains(OverviewEnv.planID) == true)
        #expect(next.text["link"] == nil)
    }

    @Test func aDailyNoteThatMayNotBeReadIsNotTold() async throws {
        for writes in [false, true] {
            let locked = try await ProgramEnv(writes: writes)
            try locked.overview.env.write("Daily/2026-12-10.md.n62lock", "N62LOCK 1 payload")
            #expect(try await locked.failure("get_daily_note") == lockedMessage)
            try locked.overview.env.write("Daily/2026-12-11.md", "N62LOCK 1 payload")
            #expect(try await locked.failure("get_daily_note", ["date": "2026-12-11"]) != "")
            for folder in ["Resources/Daily", "Private/Diary", "Vault"] {
                let env = try await ProgramEnv(mayAddToJournals: true, writes: writes, dailyFolder: folder)
                #expect(try await env.failure("get_daily_note") == WritePolicy.unavailable, "\(folder)")
            }
        }
    }

    @Test func aCreatedDailyNoteHasTheLinkOfItsNewID() async throws {
        let env = try await ProgramEnv()
        let created = try await env.call("get_daily_note", ["create": true]).structured
        #expect(created["created"] == true && created["exists"] == true)
        let link = try #require(created["link"]?.stringValue)
        let id = try #require(try env.text("Daily/2026-12-10.md").split(separator: "\n").first { $0.hasPrefix("id: ") })
        #expect(link.lowercased().contains(id.dropFirst(4).lowercased()))
        #expect(try await env.call("get_daily_note").structured["link"]?.stringValue == link)
    }

    // MARK: create_note

    @Test func aTitleMakesANoteInTheInboxWithTheNextFreeNumber() async throws {
        let env = try await ProgramEnv()
        try env.overview.env.vault.setFolderRole(.inbox, to: "Work")
        func path(_ title: String) async throws -> JSONValue? {
            try await env.call("create_note", ["title": .string(title), "content": "x"]).structured["path"]
        }
        #expect(try await path(" Plan: a/b? ") == "Work/Plan ab.md")
        #expect(try await path("plan ab") == "Work/plan ab 2.md")
        // A locked note takes the name too, and nothing tells why.
        try env.overview.env.write("Work/Secret.md.n62lock", "N62LOCK 1 payload")
        #expect(try await path("Secret") == "Work/Secret 2.md")
        // So does one iCloud has not downloaded.
        try env.overview.env.write("Work/.Far.md.icloud", "")
        try env.overview.env.write("Work/.Far 2.md.n62lock.icloud", "")
        #expect(try await path("far") == "Work/far 3.md")
        for arguments in [["title": "../?"], ["title": "a", "path": "a.md"], [:]] as [[String: JSONValue]] {
            _ = try await env.failure("create_note", arguments)
        }
    }

    // MARK: capture

    @Test func theFirstCaptureMakesTheQuickNoteAndTheNextOnesFollow() async throws {
        let env = try await ProgramEnv()
        let first = try await env.call("capture", ["text": "One\n\n"]).structured
        #expect(first["path"] == "Inbox/Scratchpad.md" && first["outcome"] == "applied" && first["link"] != nil)
        #expect(env.overview.env.vault.loadQuickNote() == "Inbox/Scratchpad.md")
        _ = try await env.call("capture", ["text": "- two"])
        _ = try await env.call("capture", ["text": "Three"])
        #expect(try env.text("Inbox/Scratchpad.md").hasSuffix("---\nOne\n\n- two\n\nThree\n"))
        #expect(env.audit.entries.map(\.tool) == ["capture", "capture", "capture"])
        #expect(try await env.failure("capture", ["text": " \n"]).contains("'text'"))
    }

    @Test func aNoteOfTheDefaultNameBecomesTheQuickNoteWithTheFirstCapture() async throws {
        for proposals in [true, false] {
            let env = try await ProgramEnv(proposals: proposals)
            try env.overview.env.write("Inbox/Scratchpad.md", "Old\n")
            let done = try await env.call("capture", ["text": "x"]).structured
            #expect(done["outcome"] == (proposals ? "proposed" : "applied"))
            #expect(env.overview.env.vault.loadQuickNote() == (proposals ? nil : "Inbox/Scratchpad.md"))
        }
    }

    @Test func aCaptureGoesToTheChosenNoteAndNeverIntoALockedOne() async throws {
        let env = try await ProgramEnv { $0.quickNoteName = nil }
        #expect(try await env.failure("capture", ["text": "x"]).contains("no quick note"))
        try env.overview.env.vault.setQuickNote("Zebra.md")
        _ = try await env.call("capture", ["text": "x"])
        #expect(try env.text("Zebra.md").hasSuffix("needle\n\nx\n"))
        for path in ["Locking.md", "Resources/Hidden.md", "Vault/2026-12-10.md", "Private/Diary/2026-12-10.md"] {
            try env.overview.env.vault.setQuickNote(path)
            let before = try env.text(path)
            _ = try await env.failure("capture", ["text": "x"])
            #expect(try env.text(path) == before, "\(path)")
        }
    }

    // MARK: add_journal_entry

    private func id(_ path: String) -> JSONValue { .string(JournalStore.identifier(for: path)) }

    @Test func anEntryOfAnOpenJournalGetsTheNextNameOfItsDay() async throws {
        let env = try await ProgramEnv()
        let entry = try await env.call("add_journal_entry", ["journal": id("Travel"), "text": "Lake"]).structured
        #expect(entry["path"] == "Travel/2026-12-10 2.md" && entry["state"] == "open")
        #expect(entry["journal"] == "Travel" && entry["date"] == "2026-12-10" && entry["link"] != nil)
        #expect(try env.text("Travel/2026-12-10 2.md").hasSuffix("Lake\n"))
        let past = try await env.call(
            "add_journal_entry", ["journal": id("Travel"), "text": "Old", "date": "2020-02-29"])
        #expect(past.structured["path"] == "Travel/2020-02-29.md")
        #expect(
            try await env.failure(
                "add_journal_entry", ["journal": id("Travel"), "text": "x", "date": "2026-02-29"]
            ).contains("'date'"))
    }

    @Test func anEntryIsNotWrittenUnderAnExcludedName() async throws {
        for app in [false, true] {
            let env = try await ProgramEnv(mayAddToJournals: true, excluded: ["Travel/2026-12-10 2.md"]) {
                if app { $0.addJournalEntry = { _, _, _ in "never" } }
            }
            let arguments: [String: JSONValue] = ["journal": id("Travel"), "text": "x"]
            #expect(try await env.failure("add_journal_entry", arguments) == WritePolicy.unavailable)
            #expect(try env.files(in: "Travel") == ["2026-12-10.md"])
        }
    }

    @Test func aJournalTheCallerMayNotKnowIsLikeOneThatIsNotThere() async throws {
        let env = try await ProgramEnv { $0.addJournalEntry = { _, _, _ in "never" } }
        let unknown = try await env.failure("add_journal_entry", ["journal": "nothing", "text": "x"])
        for path in ["Private/Diary", "Vault", "Resources/Log"] {
            #expect(try await env.failure("add_journal_entry", ["journal": id(path), "text": "x"]) == unknown)
        }
        // An excluded folder is not there with the permission either.
        let allowed = try await ProgramEnv(mayAddToJournals: true) { $0.addJournalEntry = { _, _, _ in "never" } }
        #expect(
            try await allowed.failure("add_journal_entry", ["journal": id("Resources/Log"), "text": "x"]) == unknown)
    }

    @Test func aClosedJournalTakesAnEntryOnlyThroughTheAppAndGivesNoPath() async throws {
        let app = try await ProgramEnv(mayAddToJournals: true) {
            $0.addJournalEntry = { journal, date, text in
                #expect(text == "x\n")
                return "\(journal)/\(date).md" + (journal == "Vault" ? ".n62lock" : "")
            }
        }
        for (path, state) in [("Private/Diary", "closed"), ("Vault", "locked")] {
            let entry = try await app.call("add_journal_entry", ["journal": id(path), "text": "x"])
            #expect(entry.structured["state"]?.stringValue == state)
            #expect(entry.structured["path"] == nil && entry.structured["link"] == nil)
            #expect(!entry.structured.serializedString().contains("Private"))
        }
        // Without the app, and for a caller that only proposes, nothing is written.
        for proposals in [false, true] {
            let env = try await ProgramEnv(mayAddToJournals: true, proposals: proposals) {
                if proposals { $0.addJournalEntry = { _, _, _ in "never" } }
            }
            for path in ["Private/Diary", "Vault"] {
                let before = try env.files(in: path)
                let message = try await env.failure("add_journal_entry", ["journal": id(path), "text": "x"])
                #expect(message == NoteWriteConfiguration.entryNeedsApp)
                #expect(try env.files(in: path) == before)
            }
        }
    }

    // MARK: The interface

    @Test func theAnswersOfTheWritingToolsHaveTheShapeTheyDeclare() async throws {
        for proposals in [false, true] {
            let env = try await ProgramEnv(proposals: proposals)
            try env.overview.env.write(
                "Repeat.md", "---\nid: tasks\n---\n- [ ] water @2026-12-10 every day\n- [ ] once\n")
            let calls: [(String, [String: JSONValue])] = [
                ("create_note", ["path": "New.md", "content": "x"]), ("add_task", ["text": "call"]),
                (
                    "update_task",
                    ["path": "Repeat.md", "line": 5, "expected_text": "once", "due": "2026-12-12"]
                ),
                ("complete_task", ["path": "Repeat.md", "line": 4, "expected_text": "water"]),
                ("log_habit", ["path": "Run.md", "date": "2026-12-09"]),
                ("unlog_habit", ["path": "Run.md", "date": "2026-12-10"]), ("capture", ["text": "x"]),
                ("add_journal_entry", ["journal": id("Travel"), "text": "x"]),
                ("get_daily_note", ["create": true]), ("get_daily_note", [:]),
            ]
            for (name, arguments) in calls {
                let output = try await env.call(name, arguments)
                let schema = try #require(env.tools[name]?.outputSchema)
                #expect(ToolInterfaceTests.problems(output.structured, schema) == [], "\(name)")
                if !proposals { #expect(output.structured["link"] != nil, "\(name)") }
                #expect(output.text["link"] == nil, "\(name)")
            }
        }
    }

    @Test func theToolThatWritesReplacesTheOneThatReads() async throws {
        let env = try await WriteEnv()
        let response = parse(
            await env.server.handle(
                line: line([
                    "jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": ["_meta": Env.modernMeta],
                ])))
        let tools = response?["result"]?["tools"]?.arrayValue?.filter { $0["name"] == "get_daily_note" } ?? []
        #expect(tools.count == 1)
        #expect(tools.first?["inputSchema"]?["properties"]?["max_characters"] != nil)
    }
}

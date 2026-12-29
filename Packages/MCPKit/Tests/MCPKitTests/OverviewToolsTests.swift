import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// The reading tools over a vault with notes, tasks, a habit, favorites and three journals. The clock says 2026-12-10,
/// noon in Prague; `Resources` is excluded.
struct OverviewEnv {
    static let planID = "6f1b1a52-0c1e-4d53-9b7e-3a1d5c0f7e11"
    let env: Env
    var configuration: NoteToolsConfiguration

    init(mayAddToJournals: Bool = false) async throws {
        env = try await Env(prepare: Self.prepare)
        configuration = env.configuration
        configuration.excludedFolders = ["Resources"]
        configuration.clock = { WriteEnv.now }
        configuration.timeZone = TimeZone(identifier: "Europe/Prague") ?? .gmt
        configuration.mayAddToJournals = mayAddToJournals
    }

    func tool(_ name: String) throws -> MCPTool {
        try #require((readOnlyNoteTools(configuration) + habitTools(configuration)).first { $0.name == name })
    }

    func call(_ name: String, _ arguments: [String: JSONValue] = [:]) async throws -> ToolOutput {
        try await tool(name).handler(ToolArguments(arguments))
    }

    func items(_ name: String, _ arguments: [String: JSONValue] = [:]) async throws -> [JSONValue] {
        try await call(name, arguments).structured["items"]?.arrayValue ?? []
    }

    private static func prepare(_ root: URL) throws {
        // The tasks of the sample vault would only blur the counts.
        for name in try FileManager.default.contentsOfDirectory(atPath: root.path) where !name.hasPrefix(".") {
            try FileManager.default.removeItem(at: root.appendingPathComponent(name))
        }
        /// `age`: how many minutes before the clock of the tests the file was changed.
        func write(_ path: String, age: Double, _ text: String) throws {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: WriteEnv.now.addingTimeInterval(-60 * age)], ofItemAtPath: url.path)
        }
        let tasks = """
            - [ ] later today @2026-12-10
            - [@] this morning @2026-12-10 08:00 !!!
            - [ ] old @2026-12-01 #work
              - [x] step done:2026-12-10
            - [x] finished done:2026-12-10
            - [x] finished before done:2026-12-09
            - [x] finished in a zone ahead done:2026-12-11

            """
        try write("Work/Plan.md", age: 5, "---\nid: \(planID)\n---\n# The plan\nneedle\n\n## Plan\n" + tasks)
        try write("Zebra.md", age: 1, "needle\n")
        try write("Alone.md", age: 9, "needle\n")
        try write("Board.csv", age: 20, "a,b\n")
        try write("Run.md", age: 30, "---\nid: run\nhabit: 3x week\n---\n\n## !record\n- 2026-12-10\n")
        try write("Resources/Hidden.md", age: 0, "needle\n" + tasks)
        try write("Locking.md", age: 0, "needle\n" + tasks)
        try write("Locking.md.n62lock", age: 0, "N62LOCK 1 payload")
        for name in ["Travel", "Private/Diary", "Vault", "Resources/Log"] {
            try write("\(name)/2026-12-10.md", age: 0, "needle\n" + tasks)
        }
        let store = JournalStore(vault: try Vault.open(at: root))
        try store.create(JournalSettings(path: "Travel", agents: true), forbidding: [])
        for name in ["Private/Diary", "Vault", "Resources/Log"] {
            try store.create(JournalSettings(path: name), forbidding: [])
        }
        try write(".note62/locked-folders/a.json", age: 0, #"{"version":1,"path":"Vault"}"#)
        let favorites = ["Zebra.md", "Board.csv", "Locking.md", "Private/Diary/2026-12-10.md", "Resources/Hidden.md"]
        try FavoritesStore(vault: try Vault.open(at: root)).write(
            FavoritesList(paths: favorites + ["Gone.md", "Work/Plan.md", "Alone.md"]))
    }
}

@Suite(.timeLimit(.minutes(1)))
struct OverviewToolsTests {
    @Test func recentNotesAreTheLastEditedOnesAnAgentMaySee() async throws {
        let env = try await OverviewEnv()
        let items = try await env.items("list_recent_notes")
        #expect(
            items.compactMap { $0["path"]?.stringValue } == [
                "Travel/2026-12-10.md", "Zebra.md", "Work/Plan.md", "Alone.md", "Run.md",
            ])
        #expect(items[2]["title"] == "The plan" && items[2]["name"] == "Plan")
        #expect(items[2]["modified"] == "2026-12-10T10:55:00Z")
        let link = try #require(items[2]["link"]?.stringValue.flatMap { URL(string: $0) }.flatMap(NoteLink.init(url:)))
        #expect(link == NoteLink(vaultID: env.env.vault.id, noteID: OverviewEnv.planID))
        #expect(items[1]["link"] == nil)
        // The hidden notes are the newest ones; they do not use up the limit.
        let two = try await env.items("list_recent_notes", ["limit": 2])
        #expect(two.compactMap { $0["path"]?.stringValue } == ["Travel/2026-12-10.md", "Zebra.md"])
    }

    @Test func thereIsNoLinkWhereTheVaultHasAnotherID() async throws {
        var env = try await OverviewEnv()
        env.configuration.linksNotes = false
        #expect(try await env.items("list_recent_notes").allSatisfy { $0["link"] == nil })
    }

    @Test(arguments: [
        (FavoriteOrder.custom, ["Zebra.md", "Board.csv", "Work/Plan.md", "Alone.md"]),
        (.name, ["Alone.md", "Board.csv", "Work/Plan.md", "Zebra.md"]),
        (.modified, ["Zebra.md", "Work/Plan.md", "Alone.md", "Board.csv"]),
    ])
    func favoritesComeInTheOrderOfTheApp(order: FavoriteOrder, expected: [String]) async throws {
        var env = try await OverviewEnv()
        env.configuration.favoriteOrder = { order }
        let items = try await env.items("list_favorites")
        #expect(items.compactMap { $0["path"]?.stringValue } == expected)
        #expect(items.filter { $0["kind"] == "file" }.map { $0["name"] } == ["Board.csv"])
    }

    @Test func favoritesComeInPagesAndADamagedFileIsSaid() async throws {
        let env = try await OverviewEnv()
        let first = try await env.call("list_favorites", ["limit": 3]).structured
        let cursor = try #require(first["nextCursor"])
        #expect(try await env.items("list_favorites", ["cursor": cursor]).map { $0["path"] } == ["Alone.md"])
        try env.env.write(".note62/favorites.json", "{")
        await #expect(throws: ToolError.self) { try await env.call("list_favorites") }
        try FileManager.default.removeItem(at: env.env.root.appendingPathComponent(".note62/favorites.json"))
        #expect(try await env.items("list_favorites").isEmpty)
    }

    @Test func theCountsAreThoseOfTheVisibleTasks() async throws {
        let env = try await OverviewEnv()
        #expect(
            try await env.call("count_tasks").structured
                == ["today": "2026-12-10", "dueToday": 1, "overdue": 2, "doneToday": 2])
        let listed = try await env.items("list_tasks")
        #expect(listed.map { $0["group"] } == ["overdue", "overdue", "today"])
        #expect(listed.allSatisfy { $0["noteTitle"] == "The plan" && $0["link"] != nil })
    }

    @Test func onlyJournalsOpenToAgentsAreListedWithoutThePermission() async throws {
        let env = try await OverviewEnv()
        let output = try await env.call("list_journals")
        #expect(output.structured["items"]?.arrayValue?.map { $0["name"] } == ["Travel"])
        #expect(output.structured["items"]?.arrayValue?.first?["path"] == "Travel")
        let text = output.text.serializedString()
        for name in ["Diary", "Vault", "Log"] { #expect(!text.contains(name)) }
    }

    @Test func thePermissionGivesTheNamesAndTheStatesOnly() async throws {
        let env = try await OverviewEnv(mayAddToJournals: true)
        let output = try await env.call("list_journals")
        let items = output.structured["items"]?.arrayValue ?? []
        #expect(items.map { $0["name"] } == ["Diary", "Travel", "Vault"])
        #expect(items.map { $0["state"] } == ["closed", "open", "locked"])
        #expect(items.map { $0["path"] } == [nil, "Travel", nil])
        #expect(!output.text.serializedString().contains("Private"))
        // Their notes stay out of everything else.
        for path in ["Private/Diary/2026-12-10.md", "Vault/2026-12-10.md"] {
            await #expect(throws: ToolError.self) { try await env.call("read_note", ["path": .string(path)]) }
        }
        let found = try await env.items("search_notes", ["query": "needle"]).compactMap { $0["path"]?.stringValue }
        #expect(Set(found) == ["Travel/2026-12-10.md", "Zebra.md", "Work/Plan.md", "Alone.md"])
    }

    @Test func aDamagedMarkClosesTheListToo() async throws {
        let env = try await OverviewEnv(mayAddToJournals: true)
        try env.env.write(".note62/journals/broken.json", "{")
        for name in ["list_journals", "list_recent_notes", "list_favorites", "count_tasks"] {
            let error = await #expect(throws: ToolError.self) { try await env.call(name) }
            #expect(error?.message == JournalAgentAccess.unreadableMessage)
        }
    }
}

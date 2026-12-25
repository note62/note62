import Foundation
import IndexKit
import Testing
import VaultKit

@testable import MCPKit

/// `list_habits`, `get_habit`, `log_habit` and `unlog_habit` (#1052). The clock of the tests says 2026-12-10, a
/// Thursday.
@Suite struct HabitToolsTests {
    private static let exercise = """
        ---
        habit: 3x week
        ---
        At least half an hour.\u{20}\u{20}

        ## !record
        - 2026-12-08 bike
        - 2026-12-01

        ## Other
        - 2026-11-30 not a day of the record
        """

    private static func write(_ text: String, _ path: String, in root: URL) throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func environment(proposals: Bool = false) async throws -> WriteEnv {
        try await WriteEnv(
            proposals: proposals,
            prepare: { root in
                try Self.write(Self.exercise, "Habits/Exercise.md", in: root)
                try Self.write("---\nhabit: sometimes\n---\n", "Habits/Odd.md", in: root)
                try Self.write("---\nhabit: every day\n---\n", "Resources/Hidden.md", in: root)
                try Self.write("N62LOCK 1 payload", "Habits/Secret.md.n62lock", in: root)
                // Indexed as it was before it was locked: the plain file beside its encrypted twin.
                try Self.write("---\nhabit: every day\n---\n", "Habits/Locking.md", in: root)
                try Self.write("N62LOCK 1 payload", "Habits/Locking.md.n62lock", in: root)
            })
    }

    @Test func theyAreNotAmongTheToolsOfOtherHosts() async throws {
        let env = try await environment()
        let notes = env.env.configuration
        let writes = NoteWriteConfiguration(
            notes: notes, serializer: LocalWriteSerializer(), history: env.history, audit: env.audit)
        let actor = WriteActor(name: "t")
        let common =
            noteWriteTools(writes, actor: actor).map(\.name) + readOnlyNoteTools(notes).map(\.name)
        #expect(!common.contains { $0.contains("habit") })
        #expect(habitTools(notes).allSatisfy { $0.readOnly })
        #expect(habitWriteTools(writes, actor: actor).allSatisfy { !$0.readOnly })
    }

    @Test func listsTheHabitsAnAgentMaySee() async throws {
        let env = try await environment()
        let result = await env.call("list_habits")
        #expect(!result.isError, "\(result.text)")
        let items = try #require(result.data?["items"]?.arrayValue)
        #expect(items.map { $0["path"]?.stringValue } == ["Habits/Exercise.md", "Habits/Odd.md"])
        #expect(items[0]["goal"] == "3x week")
        #expect(items[0]["state"] == "open")
        #expect(items[0]["progress"] == ["done": 1, "target": 3])
        #expect(items[0]["checkedToday"] == false)
        #expect(items[1]["state"] == "unreadable-goal")
        #expect(items[1]["hint"]?.stringValue?.contains("3x week") == true)
    }

    @Test func getsTheRecordOfARangeAndTheStatistics() async throws {
        let env = try await environment()
        let result = await env.call("get_habit", ["path": "Habits/Exercise.md", "from": "2026-12-02"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["entries"] == [["date": "2026-12-08", "note": "bike"]])
        #expect(result.data?["statistics"]?["total"] == 2)
        #expect(result.data?["statistics"]?["unit"] == "weeks")
        for path in ["Habits/Secret.md", "Habits/Locking.md", "Resources/Hidden.md", "Uvod.md"] {
            let refused = await env.call("get_habit", ["path": .string(path)])
            #expect(refused.isError, "\(path)")
        }
    }

    @Test func logsAndUnlogsADayAndKeepsTheRestOfTheNote() async throws {
        let env = try await environment()
        let logged = await env.call("log_habit", ["path": "Habits/Exercise.md", "note": "run"])
        #expect(!logged.isError, "\(logged.text)")
        #expect(logged.data?["date"] == "2026-12-10")
        let expected = Self.exercise.replacingOccurrences(
            of: "- 2026-12-08 bike", with: "- 2026-12-10 run\n- 2026-12-08 bike")
        #expect(try env.text("Habits/Exercise.md") == expected)
        #expect(env.history.versions.last?.data == Data(Self.exercise.utf8))
        #expect(env.audit.entries.last?.tool == "log_habit")

        let again = await env.call("log_habit", ["path": "Habits/Exercise.md", "note": "swim"])
        #expect(again.data?["outcome"] == "unchanged")
        #expect(again.data?["summary"]?.stringValue?.contains("already checked") == true)
        #expect(try env.text("Habits/Exercise.md") == expected)

        let removed = await env.call("unlog_habit", ["path": "Habits/Exercise.md"])
        #expect(!removed.isError, "\(removed.text)")
        #expect(try env.text("Habits/Exercise.md") == Self.exercise)
        let none = await env.call("unlog_habit", ["path": "Habits/Exercise.md"])
        #expect(none.data?["outcome"] == "unchanged")
    }

    @Test func refusesWhatMustNotBeWritten() async throws {
        let env = try await environment()
        let calls: [[String: JSONValue]] = [
            ["path": "Habits/Exercise.md", "date": "2026-12-11"],
            ["path": "Habits/Exercise.md", "date": "2026-02-30"],
            ["path": "Habits/Exercise.md", "note": "two\nlines"],
            ["path": "Habits/Secret.md"], ["path": "Habits/Locking.md"], ["path": "Resources/Hidden.md"],
            ["path": "Uvod.md"],
        ]
        for arguments in calls {
            let before = env.audit.entries.count
            let result = await env.call("log_habit", arguments)
            #expect(result.isError, "\(arguments)")
            #expect(env.audit.entries.count == before + 1)
        }
        #expect(try env.text("Habits/Exercise.md") == Self.exercise)
        #expect(env.history.versions.isEmpty)
    }

    /// A block that is never closed would swallow the new line: the record refuses, the tool says so.
    @Test func reportsAnEditTheRecordRefuses() async throws {
        let text = "---\nhabit: every day\n---\n```\nnever closed\n"
        let env = try await WriteEnv(prepare: { try Self.write(text, "Broken.md", in: $0) })
        let result = await env.call("log_habit", ["path": "Broken.md"])
        #expect(result.isError)
        #expect(result.text.contains("change other days"), "\(result.text)")
        #expect(try env.text("Broken.md") == text)
    }

    @Test func aTokenThatOnlyProposesChangesNothing() async throws {
        let env = try await environment(proposals: true)
        let result = await env.call("log_habit", ["path": "Habits/Exercise.md"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"] == "proposed")
        #expect(try env.text("Habits/Exercise.md") == Self.exercise)
    }
}

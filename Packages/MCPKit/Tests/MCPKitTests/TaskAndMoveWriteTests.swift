import Foundation
import TasksKit
import Testing
import VaultKit

@testable import MCPKit

@Suite("Write tools: tasks and moves")
struct TaskAndMoveWriteTests {
    // MARK: add_task

    @Test func addsATaskToTheDefaultNoteInTheInbox() async throws {
        let env = try await WriteEnv()
        let result = await env.call(
            "add_task",
            ["text": "Zavolat do servisu", "due": "2026-12-15 09:30", "priority": "high", "tags": ["kolo", "#auto"]])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["path"]?.stringValue == "Inbox/Tasks.md")
        let text = try env.text("Inbox/Tasks.md")
        #expect(text == "- [ ] Zavolat do servisu #kolo #auto @2026-12-15 09:30 !!!\n")
        try await env.env.sync()
        let listed = await env.call("list_tasks", ["view": "upcoming", "today": "2026-12-10"])
        #expect(listed.items.contains { $0["text"]?.stringValue?.hasPrefix("Zavolat do servisu") == true })
    }

    @Test func addsATaskUnderAHeadingOfAnExistingNote() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("# Plán\n\n## Úkoly\n\n- [ ] první\n\n## Poznámky\n\ntext\n".utf8).write(
                to: root.appendingPathComponent("Plán.md"))
        })
        let result = await env.call(
            "add_task", ["text": "druhý", "path": "Plán.md", "heading": "Úkoly", "due": "2026-12-20"])
        #expect(!result.isError, "\(result.text)")
        #expect(
            try env.text("Plán.md")
                == "# Plán\n\n## Úkoly\n\n- [ ] první\n- [ ] druhý @2026-12-20\n\n## Poznámky\n\ntext\n")
        #expect(env.history.versions.count == 1)
    }

    @Test(arguments: ["", "dva\nřádky", "x", "bad"])
    func refusesBadTaskArguments(text: String) async throws {
        let env = try await WriteEnv()
        var arguments: [String: JSONValue] = ["text": .string(text)]
        if text == "x" { arguments["due"] = "zítra" }
        if text == "bad" { arguments["priority"] = "urgent" }
        let result = await env.call("add_task", arguments)
        #expect(result.isError, "\(text)")
        #expect(!env.exists("Inbox/Tasks.md"))
    }

    @Test func aTaskCannotBeAddedUnderAMissingHeadingOfAMissingNote() async throws {
        let env = try await WriteEnv()
        let result = await env.call("add_task", ["text": "a", "path": "Nova.md", "heading": "Úkoly"])
        #expect(result.isError)
        #expect(!env.exists("Nova.md"))
    }

    // MARK: update_task

    @Test func completesATaskWithTheDate() async throws {
        let env = try await WriteEnv()
        let before = try env.text("tasks/Stavy.md")
        let result = await env.call(
            "update_task",
            ["path": "tasks/Stavy.md", "line": 5, "expected_text": "Otevřený úkol", "state": "done"])
        #expect(!result.isError, "\(result.text)")
        let after = try env.text("tasks/Stavy.md")
        #expect(after.contains("- [x] Otevřený úkol done:2026-12-10\n"))
        // Nothing else changed.
        #expect(
            before.replacingOccurrences(of: "- [ ] Otevřený úkol\n", with: "- [x] Otevřený úkol done:2026-12-10\n")
                == after)
        #expect(env.history.versions.count == 1)
    }

    @Test func changesDueDateAndPriorityAndRemovesThem() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("- [ ] Úkol @2026-12-10 !\n".utf8).write(to: root.appendingPathComponent("U.md"))
        })
        let changed = await env.call(
            "update_task",
            ["path": "U.md", "line": 1, "expected_text": "Úkol", "due": "2026-12-24 18:00", "priority": "high"])
        #expect(!changed.isError, "\(changed.text)")
        #expect(try env.text("U.md") == "- [ ] Úkol @2026-12-24 18:00 !!!\n")
        let removed = await env.call(
            "update_task", ["path": "U.md", "line": 1, "expected_text": "Úkol", "due": "none", "priority": "none"])
        #expect(!removed.isError, "\(removed.text)")
        #expect(try env.text("U.md") == "- [ ] Úkol\n")
    }

    @Test func completingARepeatingTaskOpensTheNextOccurrence() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("# Opakované\n\n- [ ] Zalít květiny every week @2026-12-10\n".utf8).write(
                to: root.appendingPathComponent("O.md"))
        })
        let result = await env.call(
            "update_task", ["path": "O.md", "line": 3, "expected_text": "Zalít květiny", "state": "done"])
        #expect(!result.isError, "\(result.text)")
        #expect(
            try env.text("O.md")
                == "# Opakované\n\n- [ ] Zalít květiny every week @2026-12-17\n"
                + "- [x] Zalít květiny every week @2026-12-10 done:2026-12-10\n")
        #expect(result.data?["nextDue"]?.stringValue == "2026-12-17")
    }

    @Test func completingACountedSeriesCountsDownAndEnds() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("- [ ] Pilulka every week 2x @2026-12-10\n".utf8).write(to: root.appendingPathComponent("P.md"))
        })
        let first = await env.call(
            "update_task", ["path": "P.md", "line": 1, "expected_text": "Pilulka", "state": "done"])
        #expect(!first.isError, "\(first.text)")
        #expect(
            try env.text("P.md")
                == "- [ ] Pilulka every week 1x @2026-12-17\n- [x] Pilulka every week 2x @2026-12-10 done:2026-12-10\n")
        // the last occurrence is completed without a next one
        let last = await env.call(
            "update_task", ["path": "P.md", "line": 1, "expected_text": "Pilulka", "state": "done"])
        #expect(!last.isError, "\(last.text)")
        #expect(
            try env.text("P.md")
                == "- [x] Pilulka every week 1x @2026-12-17 done:2026-12-10\n"
                + "- [x] Pilulka every week 2x @2026-12-10 done:2026-12-10\n")
    }

    @Test func addsATaskWithANewerRecurrenceForm() async throws {
        let env = try await WriteEnv()
        let result = await env.call(
            "add_task", ["text": "Běh every 2 weeks on mon,thu after done until 2027-06-30", "path": "B.md"])
        #expect(!result.isError, "\(result.text)")
        let task = try #require(TaskItem.parse(line: try env.text("B.md").trimmingCharacters(in: .newlines)))
        #expect(task.text == "Běh")
        #expect(task.recurrence?.token == "every 2 weeks on mon,thu after done until 2027-06-30")
    }

    @Test func reopeningACompletedRepeatingTaskRemovesTheNextOccurrence() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("# Opakované\n\n- [ ] Zalít květiny every week @2026-12-10\n".utf8).write(
                to: root.appendingPathComponent("O.md"))
        })
        for _ in 0..<2 {
            let done = await env.call(
                "update_task", ["path": "O.md", "line": 3, "expected_text": "Zalít květiny", "state": "done"])
            #expect(!done.isError, "\(done.text)")
            let open = await env.call(
                "update_task", ["path": "O.md", "line": 4, "expected_text": "Zalít květiny", "state": "open"])
            #expect(!open.isError, "\(open.text)")
            #expect(try env.text("O.md") == "# Opakované\n\n- [ ] Zalít květiny every week @2026-12-10\n")
        }
    }

    @Test func reopeningACompletedRepeatingTaskRefusesAnAccompanyingChange() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("# Opakované\n\n- [ ] Zalít květiny every week @2026-12-10\n".utf8).write(
                to: root.appendingPathComponent("O.md"))
        })
        let done = await env.call(
            "update_task", ["path": "O.md", "line": 3, "expected_text": "Zalít květiny", "state": "done"])
        #expect(!done.isError, "\(done.text)")
        let before = try env.text("O.md")
        let refused = await env.call(
            "update_task",
            ["path": "O.md", "line": 4, "expected_text": "Zalít květiny", "state": "open", "priority": "high"])
        #expect(refused.isError)
        #expect(try env.text("O.md") == before)
    }

    @Test func aTaskThatMovedIsNotMixedUpWithAnother() async throws {
        let env = try await WriteEnv()
        let before = try env.text("tasks/Stavy.md")
        let wrongLine = await env.call(
            "update_task", ["path": "tasks/Stavy.md", "line": 6, "expected_text": "Otevřený úkol", "state": "done"])
        #expect(wrongLine.isError)
        let notATask = await env.call(
            "update_task", ["path": "tasks/Stavy.md", "line": 1, "expected_text": "Stavy úkolů", "state": "done"])
        #expect(notATask.isError)
        let nothing = await env.call(
            "update_task", ["path": "tasks/Stavy.md", "line": 5, "expected_text": "Otevřený úkol"])
        #expect(nothing.isError)
        #expect(try env.text("tasks/Stavy.md") == before)
        #expect(env.history.versions.isEmpty)
    }

    @Test func findsATaskByItsIdFromListTasks() async throws {
        let env = try await WriteEnv()
        let listed = await env.call("list_tasks", ["view": "no-date", "folder": "tasks", "limit": 100])
        let task = try #require(listed.items.first { $0["text"]?.stringValue == "Otevřený úkol" })
        let id = try #require(task["id"]?.stringValue)
        let result = await env.call("update_task", ["id": .string(id), "state": "in-progress"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("tasks/Stavy.md").contains("- [@] Otevřený úkol\n"))
        let unknown = await env.call("update_task", ["id": "nope", "state": "done"])
        #expect(unknown.isError)
        let both = await env.call("update_task", ["id": .string(id), "path": "tasks/Stavy.md", "state": "done"])
        #expect(both.isError)
    }

    @Test func tasksOfHiddenNotesAreNotReachableById() async throws {
        let env = try await WriteEnv(prepare: { root in
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            try Data("- [ ] Skrytý úkol\n".utf8).write(to: root.appendingPathComponent("Resources/Skryty.md"))
        })
        let result = await env.call(
            "update_task", ["path": "Resources/Skryty.md", "line": 1, "expected_text": "Skrytý úkol", "state": "done"])
        #expect(result.isError)
        #expect(try env.text("Resources/Skryty.md") == "- [ ] Skrytý úkol\n")
    }

    // MARK: move_note

    @Test func movesANoteAndFixesTheLinksToIt() async throws {
        let env = try await WriteEnv()
        let daily = "Daily/2026/2026-12-10.md"
        #expect(try env.text(daily).contains("[[Servis kola]]"))
        let result = await env.call(
            "move_note", ["from": "Projects/Kolo/Servis kola.md", "to": "Projects/Kolo/Servis kola 2027.md"])
        #expect(!result.isError, "\(result.text)")
        #expect(!env.exists("Projects/Kolo/Servis kola.md"))
        #expect(env.exists("Projects/Kolo/Servis kola 2027.md"))
        #expect(try env.text(daily).contains("[[Servis kola 2027]]"))
        #expect((result.data?["updatedLinks"]?.intValue ?? 0) >= 1)
        // The old text of the rewritten note is in the history, the entry in the log names both paths.
        #expect(
            env.history.versions.contains {
                $0.path == daily && (String(bytes: $0.data, encoding: .utf8) ?? "").contains("[[Servis kola]]")
            })
        let entry = try #require(env.audit.entries.last)
        #expect(entry.tool == "move_note" && entry.path == "Projects/Kolo/Servis kola.md")
        #expect(entry.destination == "Projects/Kolo/Servis kola 2027.md")
        try await env.env.sync()
        let links = await env.call("get_backlinks", ["path": "Projects/Kolo/Servis kola 2027.md"])
        #expect(links.paths.contains(daily))
    }

    @Test func movesOnlyTheFileWhenToldNotToUpdateLinks() async throws {
        let env = try await WriteEnv()
        let daily = try env.text("Daily/2026/2026-12-10.md")
        let result = await env.call(
            "move_note", ["from": "Projects/Kolo/Servis kola.md", "to": "Servis kola.md", "update_links": false])
        #expect(!result.isError, "\(result.text)")
        #expect(env.exists("Servis kola.md"))
        #expect(try env.text("Daily/2026/2026-12-10.md") == daily)
    }

    @Test func neverReplacesOrLeavesTheVault() async throws {
        let env = try await WriteEnv()
        let target = try env.text("Uvod.md")
        let over = await env.call("move_note", ["from": "Areas/Sport.md", "to": "Uvod.md"])
        #expect(over.isError)
        #expect(try env.text("Uvod.md") == target)
        #expect(env.exists("Areas/Sport.md"))
        for destination in ["../Mimo.md", "/tmp/Mimo.md", "Resources/Sport.md", ".note62/Sport.md", "Sport.txt"] {
            let result = await env.call("move_note", ["from": "Areas/Sport.md", "to": .string(destination)])
            #expect(result.isError, "\(destination)")
        }
        #expect(env.exists("Areas/Sport.md"))
        let fromHidden = await env.call(
            "move_note", ["from": "Resources/Český název s diakritikou.md", "to": "Cesky.md"])
        #expect(fromHidden.isError)
        let same = await env.call("move_note", ["from": "Uvod.md", "to": "Uvod.md"])
        #expect(same.isError)
    }

    @Test func linksInHiddenNotesAreLeftAlone() async throws {
        let env = try await WriteEnv(prepare: { root in
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Resources"), withIntermediateDirectories: true)
            try Data("Odkaz na [[Plan]] zde.\n".utf8).write(to: root.appendingPathComponent("Resources/Skryta.md"))
            try Data("# P\n".utf8).write(to: root.appendingPathComponent("Solo plan.md"))
            try Data("Odkaz na [[Solo plan]] zde.\n".utf8).write(
                to: root.appendingPathComponent("Resources/Skryta2.md"))
        })
        let result = await env.call("move_note", ["from": "Solo plan.md", "to": "Solo plan 2.md"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("Resources/Skryta2.md") == "Odkaz na [[Solo plan]] zde.\n")
        #expect(result.data?["warning"]?.stringValue != nil)
        #expect(!env.history.versions.contains { $0.path.hasPrefix("Resources") })
    }
}

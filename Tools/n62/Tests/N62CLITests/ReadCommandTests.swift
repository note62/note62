import Foundation
import TasksKit
import Testing
import VaultKit

@testable import N62CLI

struct ReadCommandTests {
    let workspace: Workspace

    init() throws { workspace = try Workspace() }

    // MARK: index

    @Test func indexPrintsStatisticsAndProblems() async throws {
        let result = await n62(["index", workspace.vaultPath] + workspace.indexArguments)
        #expect(result.code == 0)
        #expect(result.err.isEmpty)
        #expect(result.out.contains("Indexed in"))
        #expect(result.out.contains("Notes "))
        #expect(result.out.contains("invalidFrontmatter"))  // the fixture has one note with a broken frontmatter
    }

    @Test func indexJSONHasTheDocumentedSchema() async throws {
        let result = await n62(["index", workspace.vaultPath, "--json"] + workspace.indexArguments)
        #expect(result.code == 0)
        let json = try result.json()
        #expect(
            Set(json.keys) == [
                "schemaVersion", "command", "vault", "indexPath", "rebuilt", "report", "stats", "issues",
            ])
        #expect(json["schemaVersion"] as? Int == 1)
        #expect(json["command"] as? String == "index")
        let stats = try #require(json["stats"] as? [String: Any])
        #expect(
            Set(stats.keys) == ["notes", "attachments", "links", "unresolvedLinks", "tags", "tasks", "issues"])
        let tree = try Vault.open(at: workspace.vault).scan()
        #expect(stats["notes"] as? Int == tree.notes.count)
        let report = try #require(json["report"] as? [String: Any])
        #expect(
            Set(report.keys) == [
                "added", "updated", "moved", "removed", "problems", "attachmentsChanged", "durationSeconds",
            ])
        #expect(report["added"] as? Int == tree.notes.count)
        let vault = try #require(json["vault"] as? [String: Any])
        #expect(Set(vault.keys) == ["id", "name", "path"])
        let issues = try #require(json["issues"] as? [[String: Any]])
        #expect(issues.contains { $0["kind"] as? String == "invalidFrontmatter" })
        #expect(Set(try #require(issues.first?.keys)) == ["path", "kind", "message"])
    }

    @Test func indexCheckListsDifferencesWithoutChangingTheIndex() async throws {
        #expect(await n62(["index", workspace.vaultPath] + workspace.indexArguments).code == 0)
        let clean = try await n62(["index", workspace.vaultPath, "--check", "--json"] + workspace.indexArguments).json()
        #expect(clean["consistent"] as? Bool == true)
        #expect(clean["check"] as? Bool == true)
        #expect(clean["indexNotes"] as? Int == clean["diskNotes"] as? Int)

        try workspace.write("Nova poznamka.md", "# Nova")
        let arguments = ["index", workspace.vaultPath, "--check"] + workspace.indexArguments
        let text = await n62(arguments)
        #expect(text.code == 0)
        #expect(text.out.contains("Only on the disk (1):"))
        #expect(text.out.contains("Nova poznamka.md: notIndexed"))
        let json = try await n62(arguments + ["--json"]).json()
        #expect(json["consistent"] as? Bool == false)
        let differences = try #require(json["differences"] as? [[String: Any]])
        #expect(differences.count == 1)
        #expect(differences.first?["side"] as? String == "diskOnly")
        #expect(Set(try #require(json["vault"] as? [String: Any]).keys) == ["id", "name", "path"])
        // The check did not index the new note: it is still missing the second time.
        #expect(try await n62(arguments + ["--json"]).json()["consistent"] as? Bool == false)
    }

    @Test func indexCheckNeedsAnIndexAndExcludesOtherFlags() async throws {
        let missing = await n62(["index", workspace.vaultPath, "--check"] + workspace.indexArguments)
        #expect(missing.code == 1)
        #expect(missing.err.contains("n62 index"))
        let both = await n62(["index", workspace.vaultPath, "--check", "--rebuild"] + workspace.indexArguments)
        #expect(both.code == 2)
    }

    @Test func secondIndexRunChangesNothingAndRebuildStartsOver() async throws {
        let arguments = ["index", workspace.vaultPath, "--json"] + workspace.indexArguments
        let first = try await n62(arguments).json()
        let second = try await n62(arguments).json()
        let secondReport = try #require(second["report"] as? [String: Any])
        #expect(secondReport["added"] as? Int == 0)
        #expect(secondReport["updated"] as? Int == 0)

        let rebuilt = try await n62(arguments + ["--rebuild"]).json()
        let firstReport = try #require(first["report"] as? [String: Any])
        let rebuiltReport = try #require(rebuilt["report"] as? [String: Any])
        #expect(rebuiltReport["added"] as? Int == firstReport["added"] as? Int)

        let deep = await n62(arguments + ["--deep"])
        #expect(deep.code == 0)
    }

    @Test func missingVaultIsAnError() async throws {
        let result = await n62(
            ["index", workspace.base.appendingPathComponent("nope").path] + workspace.indexArguments)
        #expect(result.code == 1)
        #expect(result.out.isEmpty)
        #expect(result.err.hasPrefix("n62: error: not found"))
    }

    @Test func aFileInsteadOfAVaultIsAnError() async throws {
        let result = await n62(["index", workspace.path("Uvod.md")] + workspace.indexArguments)
        #expect(result.code == 1)
        #expect(result.err.contains("n62: error:"))
    }

    // MARK: search

    @Test func searchFindsNotesIgnoringDiacritics() async throws {
        let result = await n62(["search", workspace.vaultPath, "zahrada"] + workspace.indexArguments)
        #expect(result.code == 0)
        #expect(result.out.contains("Projects/Zahrada/Plan.md"))
        #expect(!result.out.contains("\u{2}") && !result.out.contains("\u{3}"))
    }

    @Test func searchJSONHasHitsWithHighlights() async throws {
        let json = try await n62(
            ["search", workspace.vaultPath, "zahrada", "--json", "--limit", "5"] + workspace.indexArguments
        )
        .json()
        #expect(Set(json.keys) == ["schemaVersion", "command", "query", "hits"])
        #expect(json["query"] as? String == "zahrada")
        let hits = try #require(json["hits"] as? [[String: Any]])
        #expect(!hits.isEmpty && hits.count <= 5)
        let hit = try #require(hits.first)
        #expect(Set(hit.keys) == ["id", "path", "title", "snippet", "highlights", "rank"])
        let snippet = try #require(hit["snippet"] as? String)
        let highlights = try #require(hit["highlights"] as? [[String: Int]])
        let scalars = Array(snippet.unicodeScalars)
        for highlight in highlights {
            let offset = try #require(highlight["offset"])
            let length = try #require(highlight["length"])
            #expect(offset >= 0 && length > 0 && offset + length <= scalars.count)
        }
        #expect(!highlights.isEmpty)
    }

    @Test func searchWithoutResultsIsNotAnError() async throws {
        let result = await n62(["search", workspace.vaultPath, "nenalezenoxyz"] + workspace.indexArguments)
        #expect(result.code == 0)
        #expect(result.out.isEmpty)
        #expect(result.err.contains("No results"))
        let json = try await n62(["search", workspace.vaultPath, "nenalezenoxyz", "--json"] + workspace.indexArguments)
            .json()
        #expect((json["hits"] as? [Any])?.isEmpty == true)
    }

    @Test func searchFolderAndLimitAreUsed() async throws {
        let json = try await n62(
            ["search", workspace.vaultPath, "plan", "--folder", "Projects/Kolo", "--json"] + workspace.indexArguments
        ).json()
        let hits = try #require(json["hits"] as? [[String: Any]])
        #expect(!hits.isEmpty)
        #expect(hits.allSatisfy { ($0["path"] as? String)?.hasPrefix("Projects/Kolo/") == true })
        #expect(
            await n62(["search", workspace.vaultPath, "plan", "--limit", "0"] + workspace.indexArguments).code == 2)
    }

    @Test func noSyncNeedsAnExistingIndexAndDoesNotSeeNewNotes() async throws {
        let missing = await n62(["search", workspace.vaultPath, "plan", "--no-sync"] + workspace.indexArguments)
        #expect(missing.code == 1)
        #expect(missing.err.contains("n62 index"))

        #expect(await n62(["index", workspace.vaultPath] + workspace.indexArguments).code == 0)
        try workspace.write("Nova.md", "# Nova\n\nkvantovyfotonik\n")
        let stale = await n62(
            ["search", workspace.vaultPath, "kvantovyfotonik", "--no-sync"] + workspace.indexArguments)
        #expect(stale.code == 0 && stale.out.isEmpty)
        let fresh = await n62(["search", workspace.vaultPath, "kvantovyfotonik"] + workspace.indexArguments)
        #expect(fresh.out.contains("Nova.md"))
    }

    // MARK: tasks

    @Test func everyTaskViewIsAvailableAndRuns() async throws {
        #expect(Set(TaskViewName.allCases.map(\.view)) == Set(TaskView.allCases))
        #expect(TaskViewName.allCases.count == TaskView.allCases.count)
        for name in TaskViewName.allCases {
            let extra = name == .tag ? ["--tag", "zahrada"] : []
            let result = await n62(
                ["tasks", workspace.vaultPath, name.rawValue, "--today", "2026-12-10", "--json"] + extra
                    + workspace.indexArguments)
            #expect(result.code == 0, "view \(name.rawValue): \(result.err)")
            let json = try result.json()
            #expect(json["view"] as? String == name.rawValue)
            #expect(json["today"] as? String == "2026-12-10")
        }
    }

    @Test func overdueAndTodayGroupsFollowTheGivenDay() async throws {
        let json = try await n62(
            ["tasks", workspace.vaultPath, "today", "--today", "2026-12-10", "--json"] + workspace.indexArguments
        ).json()
        let groups = try #require(json["groups"] as? [[String: Any]])
        let kinds = groups.compactMap { $0["kind"] as? String }
        #expect(kinds.contains("overdue"))
        for group in groups {
            let tasks = try #require(group["tasks"] as? [[String: Any]])
            for task in tasks {
                let due = try #require((task["due"] as? [String: Any])?["date"] as? String)
                #expect(due <= "2026-12-10")  // ISO dates sort as text
            }
        }
    }

    @Test func taskJSONHasTheDocumentedFields() async throws {
        let json = try await n62(
            ["tasks", workspace.vaultPath, "overdue", "--today", "2026-12-10", "--json", "--limit", "3"]
                + workspace.indexArguments
        ).json()
        #expect(Set(json.keys) == ["schemaVersion", "command", "view", "today", "groups"])
        let groups = try #require(json["groups"] as? [[String: Any]])
        let group = try #require(groups.first)
        #expect(Set(group.keys).isSubset(of: ["kind", "date", "tasks"]) && group.keys.contains("kind"))
        let tasks = try #require(group["tasks"] as? [[String: Any]])
        let task = try #require(tasks.first)
        let required: Set<String> = ["id", "path", "line", "state", "text", "tags", "subtasks"]
        let optional: Set<String> = ["due", "priority", "recurrence", "doneDate", "blockID"]
        #expect(required.isSubset(of: Set(task.keys)))
        #expect(Set(task.keys).isSubset(of: required.union(optional)))
        #expect((task["line"] as? Int ?? 0) >= 1)
        #expect(Set(try #require(task["subtasks"] as? [String: Any]).keys) == ["total", "done"])
    }

    @Test func upcomingIsGroupedByDayAndLimitsApply() async throws {
        let json = try await n62(
            ["tasks", workspace.vaultPath, "upcoming", "--today", "2026-12-10", "--upcoming-days", "60", "--json"]
                + workspace.indexArguments
        ).json()
        let groups = try #require(json["groups"] as? [[String: Any]])
        #expect(!groups.isEmpty)
        #expect(groups.allSatisfy { $0["kind"] as? String == "day" && ($0["date"] as? String)?.count == 10 })

        let limited = try await n62(
            ["tasks", workspace.vaultPath, "no-date", "--limit", "2", "--json"] + workspace.indexArguments
        ).json()
        let count = (limited["groups"] as? [[String: Any]])?.reduce(0) { $0 + (($1["tasks"] as? [Any])?.count ?? 0) }
        #expect(count == 2)
    }

    @Test func filtersAndIncludeWork() async throws {
        let tagged = try await n62(
            ["tasks", workspace.vaultPath, "tag", "--tag", "zahrada", "--json"] + workspace.indexArguments
        ).json()
        let tasks = try #require(tagged["groups"] as? [[String: Any]]).flatMap { $0["tasks"] as? [[String: Any]] ?? [] }
        #expect(!tasks.isEmpty)
        #expect(tasks.allSatisfy { ($0["tags"] as? [String])?.contains("zahrada") == true })

        let high = try await n62(
            ["tasks", workspace.vaultPath, "no-date", "--priority", "high", "--json"] + workspace.indexArguments
        ).json()
        let highTasks = try #require(high["groups"] as? [[String: Any]]).flatMap {
            $0["tasks"] as? [[String: Any]] ?? []
        }
        #expect(highTasks.allSatisfy { $0["priority"] as? Int == 3 })

        let folder = try await n62(
            ["tasks", workspace.vaultPath, "no-date", "--folder", "tasks", "--json"] + workspace.indexArguments
        ).json()
        let folderTasks = try #require(folder["groups"] as? [[String: Any]]).flatMap {
            $0["tasks"] as? [[String: Any]] ?? []
        }
        #expect(!folderTasks.isEmpty)
        #expect(folderTasks.allSatisfy { ($0["path"] as? String)?.hasPrefix("tasks/") == true })

        let plain = await n62(
            ["tasks", workspace.vaultPath, "in-progress", "--include", "done", "--include", "cancelled"]
                + workspace.indexArguments)
        #expect(plain.code == 0)
    }

    @Test func todayDefaultsToTheDayOfNowInTheTimeZone() async throws {
        // 2026-12-10 23:00 UTC is already 12 December in the Line Islands (UTC+14) and 10 December at UTC-12.
        let now = try #require(ISO8601DateFormatter().date(from: "2026-12-10T23:00:00Z"))
        let base = ["tasks", workspace.vaultPath, "today", "--json"] + workspace.indexArguments
        let east = try await n62(base + ["--time-zone", "Pacific/Kiritimati"], now: now).json()
        #expect(east["today"] as? String == "2026-12-11")
        let west = try await n62(base + ["--time-zone", "Etc/GMT+12"], now: now).json()
        #expect(west["today"] as? String == "2026-12-10")
        let machine = try await n62(base, now: now, timeZone: TimeZone(identifier: "Pacific/Kiritimati") ?? .current)
            .json()
        #expect(machine["today"] as? String == "2026-12-11")
        let utc = try await n62(base, now: now).json()
        #expect(utc["today"] as? String == "2026-12-10")
    }

    @Test func taskUsageErrorsExitWithTwo() async throws {
        let base: [String] = ["tasks", workspace.vaultPath] + workspace.indexArguments
        let variants: [[String]] = [
            ["tag"],
            ["today", "--today", "2026-02-30"],
            ["today", "--time-zone", "Mars/Olympus"],
            ["today", "--today", "2026-12-10", "--time-zone", "UTC"],
            ["nonsense"],
            ["today", "--priority", "urgent"],
            ["today", "--limit", "0"],
            ["today", "--include", "open"],
        ]
        var all: [[String]] = variants.map { base + $0 }
        all.append(["tasks"])
        for arguments in all {
            let result = await n62(arguments)
            #expect(result.code == 2, "\(arguments.dropFirst(2))")
            #expect(result.out.isEmpty)
            #expect(!result.err.isEmpty)
        }
    }

    @Test func plainOutputIsReadable() async throws {
        let result = await n62(
            ["tasks", workspace.vaultPath, "overdue", "--today", "2026-12-10"] + workspace.indexArguments)
        #expect(result.code == 0)
        #expect(result.out.hasPrefix("overdue ("))
        #expect(result.out.contains("[ ] "))
        #expect(result.out.contains("tasks/Terminy.md:"))
    }

    // MARK: links

    @Test func brokenLinksListUnresolvedAndAmbiguous() async throws {
        let json = try await n62(["links", workspace.vaultPath, "--broken", "--json"] + workspace.indexArguments).json()
        #expect(Set(json.keys) == ["schemaVersion", "command", "links"])
        let links = try #require(json["links"] as? [[String: Any]])
        let required: Set<String> = ["path", "line", "kind", "target", "status"]
        for link in links {
            #expect(required.isSubset(of: Set(link.keys)))
            #expect(Set(link.keys).isSubset(of: required.union(["heading", "blockID"])))
        }
        func find(_ target: String, status: String) -> Bool {
            links.contains { $0["target"] as? String == target && $0["status"] as? String == status }
        }
        #expect(find("Neexistuje", status: "unresolved"))
        #expect(find("Plan", status: "ambiguous"))
        let odkazy = links.first {
            $0["path"] as? String == "format/Odkazy.md" && $0["target"] as? String == "Neexistuje"
        }
        #expect(odkazy?["line"] as? Int == 35)  // 1-based, as in an editor

        let stats = try await n62(["index", workspace.vaultPath, "--json"] + workspace.indexArguments).json()
        let unresolved = try #require((stats["stats"] as? [String: Any])?["unresolvedLinks"] as? Int)
        // The statistics count the ambiguous links as unresolved, too.
        #expect(links.count == unresolved)
        #expect(links.contains { $0["status"] as? String == "ambiguous" })
    }

    @Test func plainBrokenLinksUsePathAndLine() async throws {
        let result = await n62(["links", workspace.vaultPath, "--broken"] + workspace.indexArguments)
        #expect(result.code == 0)
        #expect(result.out.contains("format/Odkazy.md:35: unresolved wikilink Neexistuje"))
    }

    @Test func linksNeedsBroken() async throws {
        let result = await n62(["links", workspace.vaultPath] + workspace.indexArguments)
        #expect(result.code == 2)
        #expect(result.err.contains("--broken"))
    }

    // MARK: usage

    @Test func noArgumentsOrUnknownCommandIsAUsageError() async throws {
        #expect(await n62([]).code == 2)
        #expect(await n62(["frobnicate"]).code == 2)
    }

    @Test func helpAndVersionGoToStandardOutput() async throws {
        let help = await n62(["--help"])
        #expect(help.code == 0)
        #expect(help.out.contains("SUBCOMMANDS"))
        let version = await n62(["--version"])
        #expect(version.code == 0)
        #expect(!version.out.isEmpty)
    }

    @Test func terminalSafeReplacesControlCharacters() {
        #expect("a\u{1B}[31mb\nc\td".terminalSafe == "a?[31mb c d")
        #expect("Úkol – čeština".terminalSafe == "Úkol – čeština")
    }
}

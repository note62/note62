import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// `list_versions`, `read_version`, `restore_version`, `get_daily_note` and `complete_task` (docs/08, #681 part 6).
@Suite(.serialized, .timeLimit(.minutes(1))) struct VersionAndDailyToolsTests {
    private static let note = "Projects/Kolo/Servis kola.md"

    // MARK: Versions

    @Test func listsReadsAndRestoresVersions() async throws {
        let env = try await WriteEnv()
        let original = try env.text(Self.note)
        let first = String(original.split(separator: "\n").first { $0.count > 3 } ?? "")
        let edit = await env.call(
            "edit_note", ["path": .string(Self.note), "old_text": .string(first), "new_text": "ZMĚNA"])
        #expect(!edit.isError, "\(edit.text)")
        #expect(try env.text(Self.note).contains("ZMĚNA"))

        let list = await env.call("list_versions", ["path": .string(Self.note)])
        #expect(!list.isError, "\(list.text)")
        #expect(list.data?["total"]?.intValue == 1)
        let id = try #require(list.items.first?["id"]?.stringValue)

        let read = await env.call("read_version", ["path": .string(Self.note), "version": .string(id)])
        #expect(!read.isError, "\(read.text)")
        #expect(read.data?["content"]?.stringValue == original)

        let restore = await env.call("restore_version", ["path": .string(Self.note), "version": .string(id)])
        #expect(!restore.isError, "\(restore.text)")
        #expect(try env.text(Self.note) == original)
        // The text the restore replaced is a version now: the restore can be undone.
        let after = await env.call("list_versions", ["path": .string(Self.note)])
        #expect(after.data?["total"]?.intValue == 2)
        let entry = try #require(env.audit.entries.last)
        #expect(entry.tool == "restore_version" && entry.outcome == .applied)
        #expect(!env.auditText.contains("ZMĚNA"))
    }

    @Test func restoringTheCurrentTextChangesNothing() async throws {
        let env = try await WriteEnv()
        let first = String(try env.text(Self.note).split(separator: "\n").first { $0.count > 3 } ?? "")
        _ = await env.call("edit_note", ["path": .string(Self.note), "old_text": .string(first), "new_text": "ZMĚNA"])
        let id = try #require(
            await env.call("list_versions", ["path": .string(Self.note)]).items.first?["id"]?.stringValue)
        _ = await env.call("restore_version", ["path": .string(Self.note), "version": .string(id)])
        let second = try #require(
            await env.call("list_versions", ["path": .string(Self.note)]).items.first?["id"]?.stringValue)
        // The newest version holds the ZMĚNA text; restoring it after the first restore is a real change, and a
        // second restore of it is not.
        _ = await env.call("restore_version", ["path": .string(Self.note), "version": .string(second)])
        let again = await env.call("restore_version", ["path": .string(Self.note), "version": .string(second)])
        #expect(!again.isError)
        #expect(again.data?["outcome"]?.stringValue == "unchanged")
    }

    @Test func unknownVersionsAndPathsAreRefused() async throws {
        let env = try await WriteEnv()
        let unknown = await env.call("read_version", ["path": .string(Self.note), "version": "nope"])
        #expect(unknown.isError && unknown.text.contains("Version not found"), "\(unknown.text)")
        let restore = await env.call("restore_version", ["path": .string(Self.note), "version": "nope"])
        #expect(restore.isError)
        let missing = await env.call("list_versions", ["path": "Nic.md"])
        #expect(missing.isError)
        let hidden = await env.call("list_versions", ["path": ".note62/settings.json"])
        #expect(hidden.isError)
    }

    @Test func aVersionOfAnotherNoteIsNotReadThroughThisOne() async throws {
        let env = try await WriteEnv()
        let first = String(try env.text(Self.note).split(separator: "\n").first { $0.count > 3 } ?? "")
        _ = await env.call("edit_note", ["path": .string(Self.note), "old_text": .string(first), "new_text": "X"])
        let id = try #require(
            await env.call("list_versions", ["path": .string(Self.note)]).items.first?["id"]?.stringValue)
        let other = "Daily/2026/2026-12-10.md"
        let read = await env.call("read_version", ["path": .string(other), "version": .string(id)])
        #expect(read.isError)
    }

    @Test func proposalsOnlyRestoreWritesAProposal() async throws {
        let env = try await WriteEnv(proposals: true)
        let id = "v1"
        env.history.onPreserve(nil)
        _ = try await env.history.preserve(
            path: Self.note, data: Data("Starý text\n".utf8), tool: "test", protecting: [])
        let before = try env.text(Self.note)
        let restore = await env.call("restore_version", ["path": .string(Self.note), "version": .string(id)])
        #expect(!restore.isError, "\(restore.text)")
        #expect(restore.data?["outcome"]?.stringValue == "proposed")
        #expect(try env.text(Self.note) == before)
    }

    // MARK: Daily note

    private func dailyEnv(settings: String? = nil, prepare: ((URL) throws -> Void)? = nil) async throws -> WriteEnv {
        let env = try await WriteEnv(prepare: { root in
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Denik", isDirectory: true), withIntermediateDirectories: true)
            if let settings {
                let folder = root.appendingPathComponent(".note62", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(settings.utf8).write(to: folder.appendingPathComponent("settings.json"))
            }
            try prepare?(root)
        })
        try env.env.vault.setFolderRole(.journal, to: "Denik")
        return env
    }

    @Test func dailyNoteIsReportedMissingAndNotCreatedByDefault() async throws {
        let env = try await dailyEnv()
        let result = await env.call("get_daily_note")
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["path"]?.stringValue == "Denik/2026-12-10.md")
        #expect(result.data?["exists"]?.boolValue == false)
        #expect(!env.exists("Denik/2026-12-10.md"))
        #expect(env.audit.entries.isEmpty)
    }

    @Test func createsTheDailyNoteWithTheDateAsHeading() async throws {
        let env = try await dailyEnv()
        let result = await env.call("get_daily_note", ["create": true])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["created"]?.boolValue == true)
        #expect(try env.text("Denik/2026-12-10.md") == "# 2026-12-10\n")
        let read = await env.call("get_daily_note")
        #expect(read.data?["exists"]?.boolValue == true)
        #expect(read.data?["content"]?.stringValue == "# 2026-12-10\n")
        #expect(read.data?["version"]?.stringValue == noteVersion(of: "# 2026-12-10\n"))
        let again = await env.call("get_daily_note", ["create": true])
        #expect(!again.isError)
        #expect(again.data?["exists"]?.boolValue == true)
        #expect(env.audit.entries.count == 1)
    }

    @Test func createsTheNoteOfAGivenDayFromTheTemplate() async throws {
        let env = try await dailyEnv(
            settings: #"{"templatesFolder":"Sablony","dailyTemplate":"Den"}"#,
            prepare: { root in
                let folder = root.appendingPathComponent("Sablony", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("# {{title}}\n\nDatum: {{date}}\n".utf8).write(to: folder.appendingPathComponent("Den.md"))
            })
        let result = await env.call("get_daily_note", ["date": "2026-12-24", "create": true])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("Denik/2026-12-24.md") == "# 2026-12-24\n\nDatum: 2026-12-24\n")
    }

    @Test func refusesABadDateAndSwitchedOffDailyNotes() async throws {
        let env = try await dailyEnv()
        for date in ["2026-02-31", "26-1-1", "today", "2026-12-10T10:00"] {
            let result = await env.call("get_daily_note", ["date": .string(date)])
            #expect(result.isError && result.text.contains("'date'"), "\(date): \(result.text)")
        }
        try env.env.vault.setFolderRole(.journal, unused: true)
        let off = await env.call("get_daily_note", ["create": true])
        #expect(off.isError && off.text.contains("switched off"), "\(off.text)")
    }

    @Test func proposalsOnlyDailyNoteIsAProposal() async throws {
        let env = try await WriteEnv(proposals: true)
        let result = await env.call("get_daily_note", ["create": true])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"]?.stringValue == "proposed")
        #expect(result.data?["created"]?.boolValue == false)
    }

    @Test func findsTheDailyTemplateInASubfolderByNameWithoutRegardToCase() async throws {
        let env = try await dailyEnv(
            settings: #"{"templatesFolder":"Sablony","dailyTemplate":"den"}"#,
            prepare: { root in
                let folder = root.appendingPathComponent("Sablony/Podsložka", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data("Šablona {{title}}\n".utf8).write(to: folder.appendingPathComponent("Den.md"))
                try Data("Jiná\n".utf8).write(to: root.appendingPathComponent("den.md"))
            })
        let result = await env.call("get_daily_note", ["create": true])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("Denik/2026-12-10.md") == "Šablona 2026-12-10\n")
    }

    // MARK: Long texts

    @Test func aLongVersionAndAFreshDailyNoteComeInParts() async throws {
        let big = String(repeating: "řádek textu\n", count: 250)
        let env = try await dailyEnv(
            settings: #"{"templatesFolder":"Sablony","dailyTemplate":"Den"}"#,
            prepare: { root in
                let folder = root.appendingPathComponent("Sablony", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(big.utf8).write(to: folder.appendingPathComponent("Den.md"))
            })
        let created = await env.call("get_daily_note", ["create": true, "max_characters": 100])
        #expect(!created.isError, "\(created.text)")
        #expect(created.data?["truncated"]?.boolValue == true)
        #expect(created.data?["content"]?.stringValue?.count == 100)
        #expect(created.data?["nextStartCharacter"]?.intValue == 101)
        var text = created.data?["content"]?.stringValue ?? ""
        var next = created.data?["nextStartCharacter"]?.intValue
        while let start = next {
            let part = await env.call("get_daily_note", ["start_character": .int(start), "max_characters": 1000])
            text += part.data?["content"]?.stringValue ?? ""
            next = part.data?["nextStartCharacter"]?.intValue
        }
        #expect(text == (try env.text("Denik/2026-12-10.md")))
        let beyond = await env.call("get_daily_note", ["start_character": 99_999])
        #expect(beyond.isError)

        let note = "Velka.md"
        let made = await env.call("create_note", ["path": .string(note), "content": .string(big)])
        #expect(!made.isError, "\(made.text)")
        let appended = await env.call("append_to_note", ["path": .string(note), "text": "Konec"])
        #expect(!appended.isError, "\(appended.text)")
        let id = try #require(
            await env.call("list_versions", ["path": .string(note)]).items.first?["id"]?.stringValue)
        let version = await env.call(
            "read_version", ["path": .string(note), "version": .string(id), "max_characters": 50])
        #expect(!version.isError, "\(version.text)")
        #expect(version.data?["content"]?.stringValue?.count == 50)
        #expect(version.data?["truncated"]?.boolValue == true)
    }

    // MARK: complete_task

    @Test func completesATaskByLine() async throws {
        let env = try await WriteEnv()
        let path = "Ukoly.md"
        _ = await env.call("create_note", ["path": .string(path), "content": "- [ ] Zavolat\n- [ ] Napsat\n"])
        let result = await env.call(
            "complete_task", ["path": .string(path), "line": 2, "expected_text": "Napsat"])
        #expect(!result.isError, "\(result.text)")
        let text = try env.text(path)
        #expect(text.contains("- [ ] Zavolat"))
        #expect(text.contains("- [x] Napsat"), "\(text)")
        #expect(text.contains("done:"), "\(text)")
        #expect(env.audit.entries.last?.tool == "complete_task")
    }

    @Test func completeTaskRefusesAMovedTask() async throws {
        let env = try await WriteEnv()
        _ = await env.call("create_note", ["path": "Ukoly.md", "content": "- [ ] Zavolat\n"])
        let result = await env.call(
            "complete_task", ["path": "Ukoly.md", "line": 1, "expected_text": "Něco jiného"])
        #expect(result.isError)
        #expect(try env.text("Ukoly.md") == "- [ ] Zavolat\n")
    }
}

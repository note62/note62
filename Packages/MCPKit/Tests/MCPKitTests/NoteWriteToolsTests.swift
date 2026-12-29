import Foundation
import Testing
import VaultKit

@testable import MCPKit

@Suite("Write tools: notes")
struct NoteWriteToolsTests {
    // MARK: Listing

    @Test func writeToolsAreNotReadOnly() async throws {
        let env = try await WriteEnv()
        let configuration = NoteWriteConfiguration(
            notes: env.env.configuration, history: env.history, audit: env.audit)
        let tools = noteWriteTools(configuration, actor: WriteActor(name: "t"))
        #expect(
            tools.map(\.name)
                == [
                    "create_note", "append_to_note", "edit_note", "add_task", "update_task", "move_note",
                    "delete_note", "delete_file", "archive_note", "list_trash", "restore_from_trash", "empty_trash",
                    "write_note", "insert_into_note", "set_properties", "add_tag", "remove_tag", "rename_tag",
                    "create_folder", "delete_folder", "move_folder", "move_file", "write_attachment",
                    "list_versions", "read_version", "restore_version", "get_daily_note", "complete_task",
                    "capture", "add_journal_entry",
                ])
        #expect(tools.allSatisfy { !$0.readOnly })
        #expect(readOnlyNoteTools(env.env.configuration).allSatisfy { $0.readOnly })
    }

    // MARK: create_note

    @Test func createsANoteAtomicallyAndItCanBeRead() async throws {
        let env = try await WriteEnv()
        let result = await env.call(
            "create_note", ["path": "Inbox/Nový nápad.md", "content": "# Nápad\r\n\r\nText bez konce řádku"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"]?.stringValue == "applied")
        #expect(try env.text("Inbox/Nový nápad.md") == "# Nápad\n\nText bez konce řádku\n")
        try await env.env.sync()
        let read = await env.call("read_note", ["path": "Inbox/Nový nápad.md"])
        #expect(read.data?["text"]?.stringValue?.contains("Text bez konce řádku") == true)
        // No temporary file is left behind.
        let names = try FileManager.default.contentsOfDirectory(atPath: env.root.appendingPathComponent("Inbox").path)
        #expect(names == ["Nový nápad.md"])
    }

    @Test func neverReplacesAnExistingNote() async throws {
        let env = try await WriteEnv()
        let before = try env.text("Uvod.md")
        let result = await env.call("create_note", ["path": "Uvod.md", "content": "přepsáno"])
        #expect(result.isError)
        #expect(result.text.contains("already exists"))
        #expect(try env.text("Uvod.md") == before)
        // The same file under another spelling of its name (case-insensitive volumes) is not a free name either.
        let other = await env.call("create_note", ["path": "uvod.md", "content": "přepsáno"])
        if other.isError == false {
            // A case-sensitive volume: it is a different note, the first one is untouched.
            #expect(try env.text("Uvod.md") == before)
        }
    }

    @Test func createsFromATemplate() async throws {
        let env = try await WriteEnv(prepare: { root in
            let folder = root.appendingPathComponent("Templates")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("# {{title}}\n\nDatum: {{date}}\n".utf8).write(to: folder.appendingPathComponent("Schůzka.md"))
        })
        let result = await env.call(
            "create_note", ["path": "Schůzky/Porada.md", "template": "Schůzka", "content": "Body"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("Schůzky/Porada.md") == "# Porada\n\nDatum: 2026-12-10\nBody\n")
        let missing = await env.call("create_note", ["path": "Schůzky/Jina.md", "template": "Neexistuje"])
        #expect(missing.isError)
        let escaping = await env.call("create_note", ["path": "Schůzky/Jina.md", "template": "../Uvod"])
        #expect(escaping.isError)
        #expect(!env.exists("Schůzky/Jina.md"))
    }

    @Test(arguments: [
        "../Mimo.md", "a/../../Mimo.md", "/etc/Mimo.md", "Slozka/./x.md", ".note62/x.md", ".NOTE62/x.md",
        ".trash/x.md", "poznamka.txt", "bez-pripony", "a\\b.md", "a:b.md", "a/\u{07}b.md", ".md",
        ".n62d-tmp-abc.md", "x.md.n62lock", "a//", "",
    ])
    func refusesBadPaths(path: String) async throws {
        let env = try await WriteEnv()
        let result = await env.call("create_note", ["path": .string(path), "content": "x"])
        #expect(result.isError, "\(path)")
        #expect(!result.text.contains(env.root.path))
        let entries = try FileManager.default.contentsOfDirectory(atPath: env.root.deletingLastPathComponent().path)
        #expect(!entries.contains("Mimo.md"))
        #expect(!env.exists("../Mimo.md"))
    }

    @Test func refusesExcludedAndIgnoredFolders() async throws {
        let env = try await WriteEnv()
        let excluded = await env.call("create_note", ["path": "Resources/Nova.md", "content": "x"])
        #expect(excluded.isError)
        let differentCase = await env.call("create_note", ["path": "resources/Nova.md", "content": "x"])
        #expect(differentCase.isError)
        #expect(!env.exists("Resources/Nova.md"))
        let metadata = await env.call("create_note", ["path": ".note62/Nova.md", "content": "x"])
        #expect(metadata.isError)
        #expect(!env.exists(".note62/Nova.md"))
        let edit = await env.call(
            "edit_note", ["path": "Resources/Český název s diakritikou.md", "old_text": "a", "new_text": "b"])
        #expect(edit.isError)
    }

    @Test func refusesAFolderThatIsASymbolicLink() async throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        let env = try await WriteEnv(prepare: { root in
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("Odkaz"), withDestinationURL: outside)
        })
        let result = await env.call("create_note", ["path": "Odkaz/Unik.md", "content": "x"])
        #expect(result.isError)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(!result.text.contains(outside.path))
    }

    @Test func doesNotShadowALockedNote() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: root.appendingPathComponent("Tajná.md.n62lock"))
        })
        let create = await env.call("create_note", ["path": "Tajná.md", "content": "x"])
        #expect(create.isError)
        #expect(create.text.contains("locked"))
        #expect(!env.exists("Tajná.md"))
        let append = await env.call("append_to_note", ["path": "Tajná.md", "text": "x"])
        #expect(append.isError)
        let edit = await env.call("edit_note", ["path": "Tajná.md", "old_text": "a", "new_text": "b"])
        #expect(edit.isError)
        let move = await env.call("move_note", ["from": "Tajná.md", "to": "Jina.md"])
        #expect(move.isError)
        let moveOver = await env.call("move_note", ["from": "Uvod.md", "to": "Tajná.md"])
        #expect(moveOver.isError)
        #expect(try Data(contentsOf: env.root.appendingPathComponent("Tajná.md.n62lock")).count == 18)
    }

    @Test func refusesAPlainFileThatCarriesALockedPayload() async throws {
        let env = try await WriteEnv()
        let result = await env.call("create_note", ["path": "Podvrh.md", "content": "N62LOCK 1\n{}\n"])
        #expect(result.isError)
        #expect(!env.exists("Podvrh.md"))
    }

    @Test func refusesProtectedFolders() async throws {
        let env = try await WriteEnv(prepare: { root in
            let markers = root.appendingPathComponent(".note62/locked-folders")
            try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            // The file name is not the identifier LockKit would derive: a marker is honoured anyway.
            try Data(#"{"version":1,"path":"Areas"}"#.utf8).write(to: markers.appendingPathComponent("x.json"))
        })
        let create = await env.call("create_note", ["path": "Areas/Nova.md", "content": "x"])
        #expect(create.isError)
        #expect(create.text.contains("protected"))
        let deeper = await env.call("create_note", ["path": "areas/Pod/Nova.md", "content": "x"])
        #expect(deeper.isError)
        let edit = await env.call("edit_note", ["path": "Areas/Sport.md", "old_text": "a", "new_text": "b"])
        #expect(edit.isError)
        let into = await env.call("move_note", ["from": "Uvod.md", "to": "Areas/Uvod.md"])
        #expect(into.isError)
        let out = await env.call("move_note", ["from": "Areas/Sport.md", "to": "Sport.md"])
        #expect(out.isError)
        #expect(env.exists("Areas/Sport.md"))
        #expect(!env.exists("Sport.md"))
        #expect(!env.exists("Areas/Nova.md"))
    }

    @Test(arguments: ["x.json", ".x.json.icloud"])
    func refusesEveryWriteWhileAMarkOfAProtectedFolderCannotBeRead(name: String) async throws {
        let env = try await WriteEnv(prepare: { root in
            let markers = root.appendingPathComponent(".note62/locked-folders")
            try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            try Data().write(to: markers.appendingPathComponent(name))
        })
        let create = await env.call("create_note", ["path": "Areas/Nova.md", "content": "x"])
        #expect(create.isError)
        #expect(create.text.contains(ProtectedFolders.unreadableMessage))
        #expect(!env.exists("Areas/Nova.md"))
    }

    @Test func limitsTheSizeOfAnInput() async throws {
        let env = try await WriteEnv()
        let big = String(repeating: "x", count: 5000)
        let result = await env.call("create_note", ["path": "Velka.md", "content": .string(big)])
        #expect(result.isError)
        #expect(!env.exists("Velka.md"))
        let append = await env.call("append_to_note", ["path": "Uvod.md", "text": .string(big)])
        #expect(append.isError)
    }

    // MARK: append_to_note

    @Test func appendsToTheEndAndKeepsTheOldVersion() async throws {
        let env = try await WriteEnv()
        let before = try env.text("Uvod.md")
        let result = await env.call("append_to_note", ["path": "Uvod.md", "text": "- nová položka"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("Uvod.md") == before + "- nová položka\n")
        let saved = try #require(env.history.versions.first)
        #expect(saved.path == "Uvod.md")
        #expect(String(bytes: saved.data, encoding: .utf8) == before)
        #expect(result.data?["version"]?.stringValue == saved.id)
    }

    @Test func appendsToASectionBeforeTheNextHeading() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("# T\n\n## Úkoly\n\n- a\n- b\n\n## Jiné\n\ntext\n".utf8).write(
                to: root.appendingPathComponent("Seznam.md"))
        })
        let result = await env.call("append_to_note", ["path": "Seznam.md", "text": "- c", "heading": "Úkoly"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("Seznam.md") == "# T\n\n## Úkoly\n\n- a\n- b\n- c\n\n## Jiné\n\ntext\n")
        let missing = await env.call("append_to_note", ["path": "Seznam.md", "text": "x", "heading": "Nic"])
        #expect(missing.isError)
    }

    @Test func keepsWindowsLineEndings() async throws {
        let env = try await WriteEnv()
        let result = await env.call("append_to_note", ["path": "format/CRLF.md", "text": "řádek 1\nřádek 2"])
        #expect(!result.isError, "\(result.text)")
        let data = try Data(contentsOf: env.root.appendingPathComponent("format/CRLF.md"))
        let text = String(bytes: data, encoding: .utf8) ?? ""
        #expect(text.hasSuffix("řádek 1\r\nřádek 2\r\n"))
        #expect(!text.replacingOccurrences(of: "\r\n", with: "").contains("\n"))
    }

    // MARK: edit_note

    @Test func replacesAnExactUniqueText() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("# Plán\n\nAlfa beta gama.\nDelta.\n".utf8).write(to: root.appendingPathComponent("Edit.md"))
        })
        let result = await env.call(
            "edit_note", ["path": "Edit.md", "old_text": "beta", "new_text": "BETA"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("Edit.md") == "# Plán\n\nAlfa BETA gama.\nDelta.\n")
        #expect(env.history.versions.count == 1)
    }

    @Test func refusesAnAmbiguousOrMissingText() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("a b a\n".utf8).write(to: root.appendingPathComponent("Edit.md"))
        })
        let twice = await env.call("edit_note", ["path": "Edit.md", "old_text": "a", "new_text": "x"])
        #expect(twice.isError)
        #expect(twice.text.contains("2 times"))
        let none = await env.call("edit_note", ["path": "Edit.md", "old_text": "zzz", "new_text": "x"])
        #expect(none.isError)
        #expect(try env.text("Edit.md") == "a b a\n")
        #expect(env.history.versions.isEmpty)
        let all = await env.call(
            "edit_note", ["path": "Edit.md", "old_text": "a", "new_text": "x", "replace_all": true])
        #expect(!all.isError)
        #expect(try env.text("Edit.md") == "x b x\n")
    }

    @Test func matchesExactCharactersAndKeepsCRLF() async throws {
        let env = try await WriteEnv()
        // NFD "é" is not the NFC "é": an exact edit does not find it.
        let decomposed = "e\u{301}"
        try Data("Café \(decomposed)\r\nKonec\r\n".utf8).write(to: env.root.appendingPathComponent("Znaky.md"))
        let result = await env.call(
            "edit_note", ["path": "Znaky.md", "old_text": "Caf\u{E9} \(decomposed)\nKonec", "new_text": "Nic"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("Znaky.md") == "Nic\r\n")
    }

    @Test func aChangeMadeMeanwhileIsNeverOverwritten() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("Jedna dva tři\n".utf8).write(to: root.appendingPathComponent("Spor.md"))
        })
        let url = env.root.appendingPathComponent("Spor.md")
        // Somebody else rewrites the note after the tool has read it, and the text it wants to replace is gone.
        env.history.onPreserve { _ in
            try? Data("Úplně jiný text\n".utf8).write(to: url)
            env.history.onPreserve(nil)
        }
        let gone = await env.call("edit_note", ["path": "Spor.md", "old_text": "dva", "new_text": "DVA"])
        #expect(gone.isError)
        #expect(try env.text("Spor.md") == "Úplně jiný text\n")
        #expect(env.audit.entries.last?.outcome == .refused)
    }

    @Test func anEditIsRepeatedOnTheNewTextWhenItIsStillThere() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("Jedna dva tři\n".utf8).write(to: root.appendingPathComponent("Spor.md"))
        })
        let url = env.root.appendingPathComponent("Spor.md")
        env.history.onPreserve { _ in
            try? Data("Nula\nJedna dva tři\n".utf8).write(to: url)
            env.history.onPreserve(nil)
        }
        let result = await env.call("edit_note", ["path": "Spor.md", "old_text": "dva", "new_text": "DVA"])
        #expect(!result.isError, "\(result.text)")
        // The other writer's line is kept: the edit was made again on the newer text.
        #expect(try env.text("Spor.md") == "Nula\nJedna DVA tři\n")
        #expect(env.history.versions.count == 2)
    }

    @Test func aNoteThatKeepsChangingFailsInsteadOfOverwriting() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("Jedna dva tři\n".utf8).write(to: root.appendingPathComponent("Spor.md"))
        })
        let url = env.root.appendingPathComponent("Spor.md")
        let counter = Counter()
        env.history.onPreserve { _ in
            try? Data("Jedna dva tři \(counter.next())\n".utf8).write(to: url)
        }
        let result = await env.call("edit_note", ["path": "Spor.md", "old_text": "dva", "new_text": "DVA"])
        #expect(result.isError)
        #expect(result.text.contains("changed by someone else"))
        #expect(try env.text("Spor.md").contains("dva"))
        #expect(env.audit.entries.last?.outcome == .conflict)
    }

    // MARK: Safety nets

    @Test func nothingIsChangedWithoutHistory() async throws {
        let env = try await WriteEnv()
        let before = try env.text("Uvod.md")
        env.history.fails = true
        let result = await env.call("append_to_note", ["path": "Uvod.md", "text": "x"])
        #expect(result.isError)
        #expect(result.text.contains("history"))
        #expect(try env.text("Uvod.md") == before)
    }

    @Test func nothingIsChangedWhenTheAuditLogCannotBeWritten() async throws {
        let env = try await WriteEnv()
        let before = try env.text("Uvod.md")
        env.audit.failPrepare = true
        let result = await env.call("append_to_note", ["path": "Uvod.md", "text": "x"])
        #expect(result.isError)
        #expect(result.text.contains("audit"))
        #expect(try env.text("Uvod.md") == before)
        let create = await env.call("create_note", ["path": "Nova.md", "content": "x"])
        #expect(create.isError)
        #expect(!env.exists("Nova.md"))
    }

    @Test func aFailingAuditLogAfterTheChangeIsReported() async throws {
        let env = try await WriteEnv()
        env.audit.failAppend = true
        let result = await env.call("create_note", ["path": "Nova.md", "content": "x"])
        #expect(result.isError)
        #expect(result.text.contains("audit log"))
        #expect(env.exists("Nova.md"))
    }

    @Test func theAuditLogHasNoNoteText() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("Tajné heslo je ZLATÝ-KLÍČ\n".utf8).write(to: root.appendingPathComponent("Heslo.md"))
        })
        _ = await env.call("append_to_note", ["path": "Heslo.md", "text": "Další TAJNÝ-ŘÁDEK"])
        _ = await env.call("edit_note", ["path": "Heslo.md", "old_text": "ZLATÝ-KLÍČ", "new_text": "STŘÍBRNÝ-KLÍČ"])
        _ = await env.call("create_note", ["path": "Nová.md", "content": "OBSAH-NOVÉ"])
        _ = await env.call("edit_note", ["path": "Heslo.md", "old_text": "NENÍ-TAM", "new_text": "x"])
        let log = env.auditText
        #expect(!log.isEmpty)
        for secret in ["ZLATÝ-KLÍČ", "STŘÍBRNÝ-KLÍČ", "TAJNÝ-ŘÁDEK", "OBSAH-NOVÉ", "NENÍ-TAM"] {
            #expect(!log.contains(secret), "\(secret)")
        }
        #expect(env.audit.entries.allSatisfy { $0.token == "agent-one" })
        #expect(env.audit.entries.map(\.outcome) == [.applied, .applied, .applied, .refused])
        #expect(env.audit.entries.first?.version == "v1")
    }

    @Test func errorsDoNotShowThePathsOfTheServer() async throws {
        let env = try await WriteEnv()
        let calls: [(String, [String: JSONValue])] = [
            ("edit_note", ["path": "Chybi.md", "old_text": "a", "new_text": "b"]),
            ("append_to_note", ["path": "Chybi.md", "text": "a"]),
            ("move_note", ["from": "Chybi.md", "to": "Jiny.md"]),
            ("create_note", ["path": "Uvod.md"]),
            ("update_task", ["path": "Chybi.md", "line": 1, "expected_text": "x", "state": "done"]),
        ]
        for (tool, arguments) in calls {
            let result = await env.call(tool, arguments)
            #expect(result.isError, "\(tool)")
            #expect(!result.text.contains(env.root.path), "\(tool): \(result.text)")
            #expect(!result.text.contains("/private"), "\(tool)")
        }
    }

    @Test func unknownArgumentsAreRefused() async throws {
        let env = try await WriteEnv()
        let result = await env.call("create_note", ["path": "A.md", "content": "x", "overwrite": true])
        #expect(result.isError)
        #expect(!env.exists("A.md"))
    }

    // MARK: Proposals

    @Test func proposalsGoToTheInboxWithADiffAndChangeNothing() async throws {
        let env = try await WriteEnv(proposals: true)
        let before = try env.text("Uvod.md")
        let append = await env.call("append_to_note", ["path": "Uvod.md", "text": "- návrh řádku"])
        #expect(!append.isError, "\(append.text)")
        #expect(append.data?["outcome"]?.stringValue == "proposed")
        #expect(try env.text("Uvod.md") == before)
        let proposal = try #require(append.data?["proposal"]?.stringValue)
        #expect(proposal.hasPrefix("Inbox/Proposal "))
        let text = try env.text(proposal)
        #expect(text.contains("type: agent-proposal"))
        #expect(text.contains("token: \"agent-one\""))
        #expect(text.contains("target: \"Uvod.md\""))
        #expect(text.contains("```diff"))
        #expect(text.contains("+- návrh řádku"))

        let create = await env.call("create_note", ["path": "Nova.md", "content": "# Nová\n"])
        #expect(create.data?["outcome"]?.stringValue == "proposed")
        #expect(!env.exists("Nova.md"))
        let move = await env.call("move_note", ["from": "Uvod.md", "to": "Presunuto.md"])
        #expect(move.data?["outcome"]?.stringValue == "proposed")
        #expect(env.exists("Uvod.md") && !env.exists("Presunuto.md"))
        #expect(env.history.versions.isEmpty)
        #expect(env.audit.entries.map(\.outcome) == [.proposed, .proposed, .proposed])
        // Two proposals of the same second never share a name.
        let again = await env.call("append_to_note", ["path": "Uvod.md", "text": "- druhý návrh"])
        #expect(again.data?["proposal"]?.stringValue != proposal)
    }

    @Test func aProposalDiffWithBackticksIsFencedLongEnough() async throws {
        let env = try await WriteEnv(proposals: true)
        let result = await env.call("create_note", ["path": "Kod.md", "content": "```swift\nlet a = 1\n```"])
        let proposal = try #require(result.data?["proposal"]?.stringValue)
        let text = try env.text(proposal)
        #expect(text.contains("````diff"))
    }

    // MARK: Serialization

    @Test func writesRunInsideTheSerializerOfTheHost() async throws {
        let serializer = CountingSerializer()
        let env = try await WriteEnv(serializer: serializer)
        _ = await env.call("create_note", ["path": "A.md", "content": "x"])
        _ = await env.call("append_to_note", ["path": "A.md", "text": "y"])
        _ = await env.call("move_note", ["from": "A.md", "to": "B.md"])
        #expect(serializer.runs == 3)
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
        lock.withLock {
            value += 1; return value
        }
    }
}

final class CountingSerializer: WriteSerializer, @unchecked Sendable {
    private let inner = LocalWriteSerializer()
    private let counter = Counter()
    var runs: Int { counter.next() - 1 }

    func exclusively<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        _ = counter.next()
        return try await inner.exclusively(work)
    }
}

/// Docs/16: a write tool never writes to a note that is being locked (encrypted in place).
@Suite struct NoteWriteLockingTests {
    @Test func aNoteBeingLockedIsNotWritten() async throws {
        let env = try await WriteEnv()
        let before = try env.text("Uvod.md")
        env.env.vault.lockGate.begin(["Uvod.md"])
        let result = await env.call("append_to_note", ["path": "Uvod.md", "text": "- nová položka"])
        #expect(result.isError)
        #expect(try env.text("Uvod.md") == before)
        env.env.vault.lockGate.end(["Uvod.md"])
        let again = await env.call("append_to_note", ["path": "Uvod.md", "text": "- nová položka"])
        #expect(!again.isError, "\(again.text)")
    }

    @Test func aLockingThatBeginsDuringTheWriteWinsAtTheWrite() async throws {
        let env = try await WriteEnv()
        let before = try env.text("Uvod.md")
        let gate = env.env.vault.lockGate
        // The check of the path is done and the old version is being saved when the locking begins.
        env.history.onPreserve { _ in
            gate.begin(["Uvod.md"])
            env.history.onPreserve(nil)
        }
        let result = await env.call("append_to_note", ["path": "Uvod.md", "text": "- nová položka"])
        #expect(result.isError)
        #expect(try env.text("Uvod.md") == before)
        gate.end(["Uvod.md"])
    }
}

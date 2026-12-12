import Foundation
import IndexKit
import Testing
import VaultKit

@testable import MCPKit

/// Limits, fail-closed checks and the details of what a write keeps (BOM, line endings, spelling of names).
@Suite("Write tools: hardening")
struct WriteHardeningTests {
    // MARK: Size of the result

    @Test func replaceAllWithAHugeResultIsRefusedQuickly() async throws {
        let env = try await WriteEnv(configure: { $0.maxInputBytes = 1_048_576 })
        let content = String(repeating: "a", count: 1_000_000)
        #expect(!(await env.call("create_note", ["path": "Velka.md", "content": .string(content)])).isError)
        let started = Date()
        let result = await env.call(
            "edit_note",
            [
                "path": "Velka.md", "old_text": "a", "new_text": .string(String(repeating: "b", count: 1_000_000)),
                "replace_all": true,
            ])
        #expect(result.isError)
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(try env.text("Velka.md").utf8.count == 1_000_001)
    }

    @Test func aResultOverTheLimitIsRefusedBeforeItIsBuilt() async throws {
        let env = try await WriteEnv(configure: {
            $0.maxInputBytes = 1_048_576
            $0.notes.maxFileBytes = 100_000
        })
        let content = String(repeating: "ab ", count: 1000)
        #expect(!(await env.call("create_note", ["path": "Stredni.md", "content": .string(content)])).isError)
        let result = await env.call(
            "edit_note",
            [
                "path": "Stredni.md", "old_text": "ab", "new_text": .string(String(repeating: "x", count: 5000)),
                "replace_all": true,
            ])
        #expect(result.isError)
        #expect(result.text.contains("larger"))
        #expect(try env.text("Stredni.md").hasPrefix("ab ab"))
    }

    @Test func limitsTheNumberOfReplacementsAndTheSearchText() async throws {
        let env = try await WriteEnv(configure: {
            $0.maxReplacements = 5
            $0.maxSearchBytes = 100
        })
        #expect(!(await env.call("create_note", ["path": "Opak.md", "content": "a a a a a a a a"])).isError)
        let many = await env.call(
            "edit_note", ["path": "Opak.md", "old_text": "a", "new_text": "b", "replace_all": true])
        #expect(many.isError)
        let long = await env.call(
            "edit_note", ["path": "Opak.md", "old_text": .string(String(repeating: "a", count: 101)), "new_text": "b"])
        #expect(long.isError)
        #expect(try env.text("Opak.md").hasPrefix("a a a"))
    }

    @Test func searchesTextWithRepeatedPrefixesCorrectly() async throws {
        let env = try await WriteEnv()
        #expect(!(await env.call("create_note", ["path": "Kmp.md", "content": "aaabaaab aaaa"])).isError)
        let result = await env.call(
            "edit_note", ["path": "Kmp.md", "old_text": "aaab", "new_text": "X", "replace_all": true])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("Kmp.md") == "XX aaaa\n")
    }

    @Test func aHugeDiffForAProposalIsCheapAndBounded() async throws {
        let env = try await WriteEnv(proposals: true, configure: { $0.maxInputBytes = 1_048_576 })
        let lines = (0..<20_000).map { "řádek \($0)" }.joined(separator: "\n")
        let text = String(lines.prefix(900_000))
        let started = Date()
        let result = await env.call("create_note", ["path": "Navrh.md", "content": .string(text)])
        #expect(!result.isError, "\(result.text)")
        let changed = await env.call(
            "append_to_note", ["path": "Uvod.md", "text": .string(String(text.reversed().prefix(900_000)))])
        #expect(!changed.isError, "\(changed.text)")
        #expect(Date().timeIntervalSince(started) < 15)
    }

    // MARK: Protected folders fail closed

    @Test func aDamagedMarkerOfAProtectedFolderStopsEveryWrite() async throws {
        let env = try await WriteEnv(prepare: { root in
            let markers = root.appendingPathComponent(".note62/locked-folders")
            try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            try Data("not json".utf8).write(to: markers.appendingPathComponent("broken.json"))
        })
        for (tool, arguments) in [
            ("create_note", ["path": JSONValue.string("Nova.md"), "content": "x"]),
            ("append_to_note", ["path": "Uvod.md", "text": "x"]),
            ("edit_note", ["path": "Uvod.md", "old_text": "a", "new_text": "b"]),
            ("move_note", ["from": "Uvod.md", "to": "Jina.md"]),
        ] {
            let result = await env.call(tool, arguments)
            #expect(result.isError, "\(tool)")
            #expect(result.text.contains("cannot be read"), "\(tool): \(result.text)")
        }
        #expect(!env.exists("Nova.md") && env.exists("Uvod.md"))
    }

    @Test func aMarkerWithoutAPathAlsoStopsWrites() async throws {
        let env = try await WriteEnv(prepare: { root in
            let markers = root.appendingPathComponent(".note62/locked-folders")
            try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            try Data(#"{"version":1}"#.utf8).write(to: markers.appendingPathComponent("x.json"))
        })
        #expect((await env.call("create_note", ["path": "Nova.md", "content": "x"])).isError)
    }

    // MARK: Spelling of names

    @Test func aTwinThatDiffersInCaseOrNormalizationIsRefused() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: root.appendingPathComponent("Tajná.md.n62lock"))
        })
        let decomposed = "Tajná.md".decomposedStringWithCanonicalMapping
        for name in ["tajná.md", "TAJNÁ.md", decomposed, "Tajná.MD"] {
            let result = await env.call("create_note", ["path": .string(name), "content": "x"])
            #expect(result.isError, "\(name)")
        }
        let into = await env.call("move_note", ["from": "Uvod.md", "to": "tajná.md"])
        #expect(into.isError)
        let entries = try FileManager.default.contentsOfDirectory(atPath: env.root.path)
        #expect(!entries.contains { $0.lowercased().hasPrefix("taj") && !$0.hasSuffix(".n62lock") })
    }

    @Test func aNoteThatDiffersOnlyInCaseIsNotCreatedNorUsedAsATarget() async throws {
        let env = try await WriteEnv()
        let create = await env.call("create_note", ["path": "UVOD.md", "content": "x"])
        #expect(create.isError)
        let move = await env.call("move_note", ["from": "Areas/Sport.md", "to": "uvod.md"])
        #expect(move.isError)
        #expect(env.exists("Areas/Sport.md"))
    }

    @Test func aCaseOnlyRenameOfTheNoteItselfIsAllowed() async throws {
        let env = try await WriteEnv()
        let result = await env.call("move_note", ["from": "Areas/Sport.md", "to": "Areas/SPORT.md"])
        #expect(!result.isError, "\(result.text)")
        let names = try FileManager.default.contentsOfDirectory(atPath: env.root.appendingPathComponent("Areas").path)
        #expect(names.contains("SPORT.md") && !names.contains("Sport.md"))
    }

    // MARK: BOM and line endings

    @Test func keepsTheBOMAndTheLineEndingsOfAMixedNote() async throws {
        let original = "\u{FEFF}# Smíšená\r\nprvní\r\ndruhý\r\ntřetí\nčtvrtý\n"
        let env = try await WriteEnv(prepare: { root in
            try Data(original.utf8).write(to: root.appendingPathComponent("Smisena.md"))
        })
        let append = await env.call("append_to_note", ["path": "Smisena.md", "text": "pátý\nšestý"])
        #expect(!append.isError, "\(append.text)")
        let bytes = try Data(contentsOf: env.root.appendingPathComponent("Smisena.md"))
        #expect(bytes.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(Array(bytes) == Array((original + "pátý\r\nšestý\r\n").utf8))
        let edit = await env.call("edit_note", ["path": "Smisena.md", "old_text": "druhý", "new_text": "2.\nřádek"])
        #expect(!edit.isError, "\(edit.text)")
        let afterBytes = try Data(contentsOf: env.root.appendingPathComponent("Smisena.md"))
        let after = String(bytes: afterBytes.dropFirst(3), encoding: .utf8)
        #expect(afterBytes.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(after?.contains("2.\r\nřádek\r\n") == true)
        #expect(after?.contains("třetí\nčtvrtý\n") == true)
        #expect(after?.hasPrefix("# Smíšená\r\n") == true)
        // The history holds the bytes the note had, BOM included.
        let saved = try #require(env.history.versions.first)
        #expect(saved.data.starts(with: [0xEF, 0xBB, 0xBF]))
        #expect(Array(saved.data) == Array(original.utf8))
    }

    @Test func aNoteWithAnInsertionInASectionKeepsItsCRLF() async throws {
        let original = "# T\r\n\r\n## Úkoly\r\n- a\r\n\r\n## Jiné\r\nx\r\n"
        let env = try await WriteEnv(prepare: { root in
            try Data(original.utf8).write(to: root.appendingPathComponent("Crlf.md"))
        })
        let result = await env.call("append_to_note", ["path": "Crlf.md", "text": "- b", "heading": "Úkoly"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("Crlf.md") == "# T\r\n\r\n## Úkoly\r\n- a\r\n- b\r\n\r\n## Jiné\r\nx\r\n")
    }

    @Test func refusesAPayloadOfALockedNoteBehindABOM() async throws {
        let env = try await WriteEnv()
        let result = await env.call("create_note", ["path": "Podvrh.md", "content": "\u{FEFF}N62LOCK 1\n{}\n"])
        #expect(result.isError)
        #expect(!env.exists("Podvrh.md"))
    }

    // MARK: move_note

    @Test func movingWithoutLinksLeavesAttachmentsAndOtherNotesAlone() async throws {
        let env = try await WriteEnv(prepare: { root in
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Prilohy"), withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: root.appendingPathComponent("Prilohy/obr.png"))
            try Data("# A\n\n![](Prilohy/obr.png)\n".utf8).write(to: root.appendingPathComponent("A.md"))
            try Data("Viz [[A]].\n".utf8).write(to: root.appendingPathComponent("B.md"))
        })
        let result = await env.call("move_note", ["from": "A.md", "to": "Slozka/A.md", "update_links": false])
        #expect(!result.isError, "\(result.text)")
        #expect(env.exists("Slozka/A.md") && !env.exists("A.md"))
        #expect(env.exists("Prilohy/obr.png"))
        #expect(try env.text("Slozka/A.md") == "# A\n\n![](Prilohy/obr.png)\n")
        #expect(try env.text("B.md") == "Viz [[A]].\n")
        #expect(result.data?["movedAttachments"]?.intValue == 0)
    }

    @Test func aMoveThatRewritesTooManyNotesIsRefused() async throws {
        let env = try await WriteEnv(
            prepare: { root in
                try Data("# A\n".utf8).write(to: root.appendingPathComponent("A.md"))
                for index in 1...3 {
                    try Data("Viz [[A]].\n".utf8).write(to: root.appendingPathComponent("Odkaz \(index).md"))
                }
            }, configure: { $0.maxRewrittenNotes = 2 })
        let result = await env.call("move_note", ["from": "A.md", "to": "B.md"])
        #expect(result.isError)
        #expect(result.text.contains("update_links"))
        #expect(env.exists("A.md") && !env.exists("B.md"))
        let links = await env.call("move_note", ["from": "A.md", "to": "B.md", "update_links": false])
        #expect(!links.isError, "\(links.text)")
    }

    @Test func aMoveListsTheVersionsOfAllRewrittenNotes() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("# A\n".utf8).write(to: root.appendingPathComponent("A.md"))
            for index in 1...2 { try Data("Viz [[A]].\n".utf8).write(to: root.appendingPathComponent("O\(index).md")) }
        })
        let result = await env.call("move_note", ["from": "A.md", "to": "B.md"])
        #expect(!result.isError, "\(result.text)")
        let listed = result.data?["versions"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(listed.count == 2)
        #expect(Set(env.audit.entries.last?.version?.split(separator: ",").map(String.init) ?? []) == Set(listed))
    }

    @Test func aFailedMoveThatCouldNotBeUndoneDoesNotClaimNothingChanged() {
        let undone = NoteWriter.describe(LinkRefactorError.failed(path: "A.md", message: "", rolledBack: true))
        let stuck = NoteWriter.describe(LinkRefactorError.failed(path: "A.md", message: "", rolledBack: false))
        #expect(!"\(stuck)".contains("Nothing was changed"))
        #expect("\(undone)".contains("undone"))
    }

    // MARK: Audit of refusals, quotas

    @Test func refusalsOfTheArgumentsAreInTheAuditLogToo() async throws {
        let env = try await WriteEnv()
        _ = await env.call("create_note", ["path": "../ven.md", "content": "x"])
        _ = await env.call("append_to_note", ["path": "Uvod.md", "text": .string(String(repeating: "x", count: 5000))])
        _ = await env.call("update_task", ["id": "neexistuje", "state": "done"])
        _ = await env.call("edit_note", ["path": "Uvod.md"])
        let refused = env.audit.entries.filter { $0.outcome == .refused }
        #expect(refused.count == 4)
        #expect(refused.first?.path == "../ven.md")
        #expect(!env.auditText.contains(String(repeating: "x", count: 100)))
    }

    @Test func aTokenCannotWriteMoreOftenThanTheLimit() async throws {
        let env = try await WriteEnv(configure: { $0.writesPerMinute = 3 })
        for index in 1...3 {
            #expect(!(await env.call("create_note", ["path": "N\(index).md", "content": "x"])).isError)
        }
        let over = await env.call("create_note", ["path": "N4.md", "content": "x"])
        #expect(over.isError)
        #expect(over.text.contains("Too many"))
        #expect(!env.exists("N4.md"))
        #expect(env.audit.entries.last?.outcome == .refused)
    }

    @Test func aTokenCannotFillTheInboxWithProposals() async throws {
        let env = try await WriteEnv(proposals: true, configure: { $0.maxPendingProposals = 3 })
        for index in 1...3 {
            #expect(!(await env.call("create_note", ["path": "P\(index).md", "content": "x"])).isError)
        }
        let over = await env.call("create_note", ["path": "P4.md", "content": "x"])
        #expect(over.isError)
        #expect(over.text.contains("proposals"))
        let inbox = try FileManager.default.contentsOfDirectory(atPath: env.root.appendingPathComponent("Inbox").path)
        #expect(inbox.filter { $0.hasPrefix("Proposal ") }.count == 3)
    }

    @Test func theNameOfAProposalIsBoundedInBytes() async throws {
        let env = try await WriteEnv(proposals: true)
        let name = String(repeating: "漢", count: 80)  // 240 bytes
        let result = await env.call("create_note", ["path": .string(name + ".md"), "content": "x"])
        #expect(!result.isError, "\(result.text)")
        let file = try #require(result.data?["proposal"]?.stringValue)
        #expect(VaultPath.name(of: file).utf8.count <= 255)
    }

    // MARK: Second review

    @Test func refusalsOverTheRateLimitAreLoggedOncePerMinuteWithTheirCount() async throws {
        let env = try await WriteEnv(configure: { $0.writesPerMinute = 2 })
        for index in 1...2 { _ = await env.call("create_note", ["path": "R\(index).md", "content": "x"]) }
        for _ in 1...50 { #expect((await env.call("create_note", ["path": "Rx.md", "content": "x"])).isError) }
        let refusals = env.audit.entries.filter { $0.outcome == .refused }
        #expect(refusals.count == 1)
        #expect(refusals.first?.summary.contains("1 call") == true)
    }

    @Test func theProposalModeWorksForTasksToo() async throws {
        let env = try await WriteEnv(proposals: true)
        let before = try env.text("Daily/2026/2026-12-10.md")
        let added = await env.call("add_task", ["text": "Navržený úkol", "path": "Daily/2026/2026-12-10.md"])
        #expect(!added.isError, "\(added.text)")
        #expect(added.data?["outcome"]?.stringValue == "proposed")
        let list = await env.call("list_tasks", ["view": "today", "limit": 100])
        let task = list.data?["tasks"]?.arrayValue?.first
        let line = task?["line"]?.intValue
        let text = task?["text"]?.stringValue
        let path = task?["path"]?.stringValue
        let updated = await env.call(
            "update_task",
            [
                "path": .string(path ?? "Daily/2026/2026-12-10.md"), "line": .int(line ?? 1),
                "expected_text": .string(text ?? ""), "state": "done",
            ])
        if !updated.isError { #expect(updated.data?["outcome"]?.stringValue == "proposed") }
        #expect(try env.text("Daily/2026/2026-12-10.md") == before)
        let inbox = try FileManager.default.contentsOfDirectory(atPath: env.root.appendingPathComponent("Inbox").path)
        #expect(inbox.contains { $0.contains("add_task") })
    }

    @Test func aProposedMoveHasItsDestinationInTheAuditLog() async throws {
        let env = try await WriteEnv(proposals: true)
        let result = await env.call("move_note", ["from": "Areas/Sport.md", "to": "Areas/Sport 2.md"])
        #expect(!result.isError, "\(result.text)")
        #expect(env.audit.entries.last?.destination == "Areas/Sport 2.md")
        #expect(env.exists("Areas/Sport.md"))
    }

    @Test(.enabled(if: geteuid() != 0, "root ignores the permissions"))
    func anInboxThatCannotBeReadStopsProposals() async throws {
        let env = try await WriteEnv(proposals: true)
        let inbox = env.root.appendingPathComponent("Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: inbox.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: inbox.path) }
        let result = await env.call("create_note", ["path": "Navrh.md", "content": "x"])
        #expect(result.isError)
        #expect(result.text.contains("cannot be read") || result.text.contains("not available"), "\(result.text)")
    }

    @Test func aNoteLockedWhileItsTextWasBeingKeptLeavesNoPlainCopy() async throws {
        let env = try await WriteEnv()
        let root = env.root
        env.history.onPreserve { _ in
            // The owner locks the note right now: the lock file appears, the plain note goes.
            try? Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: root.appendingPathComponent("Uvod.md.n62lock"))
        }
        let result = await env.call("append_to_note", ["path": "Uvod.md", "text": "x"])
        #expect(result.isError)
        #expect(result.text.contains("locked"))
        #expect(!env.history.versions.contains { $0.path == "Uvod.md" })
        #expect(!(try env.text("Uvod.md")).hasSuffix("x\n"))
    }

    @Test func aMoveProtectsItsEarlierVersionsWhenKeepingTheNext() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("# A\n".utf8).write(to: root.appendingPathComponent("A.md"))
            for index in 1...3 { try Data("Viz [[A]].\n".utf8).write(to: root.appendingPathComponent("O\(index).md")) }
        })
        let result = await env.call("move_note", ["from": "A.md", "to": "B.md"])
        #expect(!result.isError, "\(result.text)")
        let lists = env.history.protectedLists
        #expect(lists.count == 3)
        #expect(lists.map(\.count) == [0, 1, 2])
    }

    // MARK: Third review

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time = WriteEnv.now
        var now: Date { lock.withLock { time } }
        func advance(_ seconds: TimeInterval) { lock.withLock { time = time.addingTimeInterval(seconds) } }
    }

    @Test func theLastRefusalsOfAFloodAreLoggedWhenTheTokenWritesAgain() async throws {
        let clock = Clock()
        let env = try await WriteEnv(configure: {
            $0.writesPerMinute = 2
            $0.notes.clock = { clock.now }
        })
        for index in 1...2 { _ = await env.call("create_note", ["path": "R\(index).md", "content": "x"]) }
        for _ in 1...4 { _ = await env.call("create_note", ["path": "Rx.md", "content": "x"]) }
        #expect(env.audit.entries.filter { $0.outcome == .refused }.count == 1)
        clock.advance(61)
        #expect(!(await env.call("create_note", ["path": "R3.md", "content": "x"])).isError)
        let refused = env.audit.entries.filter { $0.outcome == .refused }
        #expect(refused.count == 2)
        #expect(refused.last?.summary.contains("3 more") == true)
    }

    private struct LockingSerializer: WriteSerializer {
        // A box, not the URL: the vault folder is only known after the environment has been made.
        let root: RootBox
        func exclusively<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
            // The owner locks the note just before the file is created.
            try Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: root.url.appendingPathComponent("Nova.md.n62lock"))
            return try work()
        }
    }

    @Test func aLockedTwinThatAppearsBeforeTheFileIsCreatedStopsTheCreate() async throws {
        let holder = RootBox()
        let env = try await WriteEnv(serializer: LockingSerializer(root: holder))
        holder.url = env.root
        let result = await env.call("create_note", ["path": "Nova.md", "content": "x"])
        #expect(holder.url != URL(fileURLWithPath: "/"))
        #expect(env.exists("Nova.md.n62lock"))
        #expect(result.isError)
        #expect(!env.exists("Nova.md"))
    }

    final class RootBox: @unchecked Sendable {
        var url = URL(fileURLWithPath: "/")
    }

    @Test func aFailingCheckAfterTheVersionWasSavedForgetsOnlyThatVersion() async throws {
        let env = try await WriteEnv()
        #expect(!(await env.call("append_to_note", ["path": "Uvod.md", "text": "a"])).isError)
        #expect(env.history.versions.count == 1)
        let root = env.root
        env.history.onPreserve { _ in
            let markers = root.appendingPathComponent(".note62/locked-folders")
            try? FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            try? Data("not json".utf8).write(to: markers.appendingPathComponent("broken.json"))
        }
        let result = await env.call("append_to_note", ["path": "Uvod.md", "text": "b"])
        #expect(result.isError)
        // The check could not be made: the older version stays, the one just saved goes, nothing is written.
        #expect(env.history.versions.count == 1)
        #expect(!(try env.text("Uvod.md")).contains("b\n"))
    }

    @Test func aMoveStopsWhenARewrittenNoteIsLockedMeanwhile() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("# A\n".utf8).write(to: root.appendingPathComponent("A.md"))
            for index in 1...2 { try Data("Viz [[A]].\n".utf8).write(to: root.appendingPathComponent("O\(index).md")) }
        })
        let root = env.root
        env.history.onPreserve { path in
            if path == "O2.md" {
                try? Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: root.appendingPathComponent("O2.md.n62lock"))
            }
        }
        let result = await env.call("move_note", ["from": "A.md", "to": "B.md"])
        #expect(result.isError)
        #expect(env.exists("A.md") && !env.exists("B.md"))
        #expect(!env.history.versions.contains { $0.path == "O2.md" })
    }
}

@Suite("Write tools: protected folder markers")
struct WriteMarkerTests {
    @Test func protectedFoldersThatCannotBeReadAreNotTakenForEveryNoteLocked() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("guard-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let vault = try Vault.open(at: root)
        let rules = WriteGuard(vault: vault, excludedFolders: [])
        #expect(try rules.certainlyLocked(among: ["A.md", "B/C.md"]).isEmpty)
        let markers = root.appendingPathComponent(".note62/locked-folders")
        try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
        try Data(#"{"version":1,"path":"B"}"#.utf8).write(to: markers.appendingPathComponent("b.json"))
        try Data("N62LOCK 1\n{}\nAAAA\n".utf8).write(to: root.appendingPathComponent("A.md.n62lock"))
        #expect(try rules.certainlyLocked(among: ["A.md", "B/C.md", "D.md"]) == ["A.md", "B/C.md"])
        try Data("not json".utf8).write(to: markers.appendingPathComponent("broken.json"))
        #expect(throws: ToolError.self) { _ = try rules.certainlyLocked(among: ["A.md", "D.md"]) }
    }
}

extension WriteHardeningTests {
    @Test func theHeaderOfAProposalCutInsideACharacterIsStillRead() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let frontmatter = "---\nstatus: pending\n---\n"
        // The 2048-byte head ends after the first byte of the three-byte character.
        let text = frontmatter + String(repeating: "a", count: 2047 - frontmatter.utf8.count) + "漢漢"
        let file = directory.appendingPathComponent("Proposal x.md")
        try Data(text.utf8).write(to: file)
        let read = try #require(NoteWriter.readHead(file))
        #expect(read.0.contains("status: pending"))
        #expect(read.1 == text.utf8.count)
    }
}

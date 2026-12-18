import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// `add_tag`, `remove_tag`, `rename_tag`, `create_folder` and `delete_folder` (docs/08, #681 part 4).
@Suite("Write tools: tags and folders", .serialized, .timeLimit(.minutes(1)))
struct TagAndFolderToolsTests {
    private static let lockPayload = Data("N62LOCK 1\n{}\nAAAA\n".utf8)

    private func protectFolder(_ name: String) -> (URL) throws -> Void {
        { root in
            let markers = root.appendingPathComponent(".note62/locked-folders")
            try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            try Data(#"{"version":1,"path":"\#(name)"}"#.utf8).write(to: markers.appendingPathComponent("x.json"))
        }
    }

    // MARK: Text

    @Test func renamesInlineAndFrontmatterTagsAndSubtagsButNotCodeOrOtherTags() throws {
        let text = """
            ---
            title: A
            tags: [Plan, other]
            ---
            Text #plan and #plan/sub, #planet stays.
            `#plan` in code stays.
            """
        let result = try #require(
            try retagged(text) { name in
                let key = name.lowercased()
                if key == "plan" { return .replace("work") }
                if key.hasPrefix("plan/") { return .replace("work" + key.dropFirst(4)) }
                return .keep
            })
        #expect(result.text.contains("Text #work and #work/sub, #planet stays."))
        #expect(result.text.contains("`#plan` in code stays."))
        #expect(result.text.contains("tags:\n  - work\n  - other\n"))
        #expect(result.count == 3)
    }

    @Test func removingATagKeepsTheTextTidy() throws {
        let text = "One #a two #b\n#a\nthree #a, four\n"
        let result = try #require(try retagged(text) { $0 == "a" ? .remove : .keep })
        #expect(result.text == "One two #b\n\nthree, four\n", "\(result.text.debugDescription)")
        #expect(try retagged("nothing here\n") { _ in .remove } == nil)
    }

    @Test func removingTheLastFrontmatterTagDropsTheProperty() throws {
        let result = try #require(try retagged("---\ntags:\n  - a\ntitle: T\n---\nBody\n") { _ in .remove })
        #expect(result.text == "---\ntitle: T\n---\nBody\n")
    }

    @Test func tagNamesAreChecked() throws {
        #expect(try tagName("#Projekt/Žába") == "Projekt/Žába")
        for bad in ["", "#", "1abc", "a b", "a//b", "a/", "f00", "a:b", "#a,b"] {
            #expect(throws: ToolError.self, "\(bad)") { try tagName(bad) }
        }
    }

    // MARK: add_tag and remove_tag

    @Test func addTagPutsItInTheFrontmatterAndKeepsTheHistory() async throws {
        let env = try await WriteEnv()
        try env.env.write("Plain.md", "Body #inline\n")
        try env.env.write("Framed.md", "---\ntitle: F\ntags:\n  - one\n---\nBody\n")
        let plain = await env.call("add_tag", ["path": "Plain.md", "tag": "#Nový"])
        #expect(!plain.isError, "\(plain.text)")
        #expect(try env.text("Plain.md") == "---\ntags:\n  - Nový\n---\nBody #inline\n")
        let framed = await env.call("add_tag", ["path": "Framed.md", "tag": "two"])
        #expect(!framed.isError, "\(framed.text)")
        #expect(try env.text("Framed.md") == "---\ntitle: F\ntags:\n  - one\n  - two\n---\nBody\n")
        #expect(env.history.versions.map(\.path) == ["Plain.md", "Framed.md"])
        // The note has it already (inline, other spelling): nothing is written.
        let again = await env.call("add_tag", ["path": "Plain.md", "tag": "INLINE"])
        #expect(again.data?["outcome"]?.stringValue == "unchanged")
        #expect(env.history.versions.count == 2)
    }

    @Test func addTagRefusesBadInputAndLockedNotes() async throws {
        let env = try await WriteEnv()
        try env.env.write("Note.md", "x\n")
        let bad = await env.call("add_tag", ["path": "Note.md", "tag": "two words"])
        #expect(bad.isError && bad.text.contains("Invalid"), "\(bad.text)")
        try Self.lockPayload.write(to: env.root.appendingPathComponent("Secret.md.n62lock"))
        let locked = await env.call("add_tag", ["path": "Secret.md", "tag": "a"])
        #expect(locked.isError)
        let broken = await env.call("add_tag", ["path": "Note.md", "tag": "a", "extra": true])
        #expect(broken.isError)
        #expect(try env.text("Note.md") == "x\n")
    }

    @Test func removeTagTakesOutTheTagAndNotItsSubtags() async throws {
        let env = try await WriteEnv()
        try env.env.write("N.md", "---\ntags: [a, a/b]\n---\nText #a and #a/b\n")
        let result = await env.call("remove_tag", ["path": "N.md", "tag": "A"])
        #expect(!result.isError, "\(result.text)")
        #expect(try env.text("N.md") == "---\ntags:\n  - a/b\n---\nText and #a/b\n")
        let missing = await env.call("remove_tag", ["path": "N.md", "tag": "zzz"])
        #expect(missing.data?["outcome"]?.stringValue == "unchanged")
    }

    // MARK: rename_tag

    @Test func renameTagChangesEveryNoteAndSaysHowMany() async throws {
        let env = try await WriteEnv()
        try env.env.write("Tags/One.md", "---\ntags: [proj]\n---\nBody\n")
        try env.env.write("Tags/Two.md", "Inline #proj/sub and #other\n")
        try env.env.write("Tags/Three.md", "No tag #projekt\n")
        try env.env.write("Resources/Hidden.md", "Hidden #proj\n")
        let result = await env.call("rename_tag", ["from": "#proj", "to": "work"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["changedNotes"]?.intValue == 2, "\(result.text)")
        #expect(try env.text("Tags/One.md") == "---\ntags:\n  - work\n---\nBody\n")
        #expect(try env.text("Tags/Two.md") == "Inline #work/sub and #other\n")
        #expect(try env.text("Tags/Three.md") == "No tag #projekt\n")
        #expect(try env.text("Resources/Hidden.md") == "Hidden #proj\n")
        #expect(Set(env.history.versions.map(\.path)).isSuperset(of: ["Tags/One.md", "Tags/Two.md"]))
        let entry = try #require(env.audit.entries.last)
        #expect(entry.tool == "rename_tag" && entry.outcome == .applied)
        let same = await env.call("rename_tag", ["from": "work", "to": "WORK"])
        #expect(!same.isError)
        let identical = await env.call("rename_tag", ["from": "work", "to": "#work"])
        #expect(identical.isError)
    }

    @Test func renameTagOfAnUnknownTagChangesNothing() async throws {
        let env = try await WriteEnv()
        let result = await env.call("rename_tag", ["from": "nikdy-nebylo", "to": "x"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["changedNotes"]?.intValue == 0)
        #expect(result.data?["outcome"]?.stringValue == "unchanged")
    }

    @Test func renameTagIsRefusedWhenItWouldTouchTooManyNotes() async throws {
        let env = try await WriteEnv(configure: { $0.maxRewrittenNotes = 1 })
        try env.env.write("A.md", "#many\n")
        try env.env.write("B.md", "#many\n")
        let result = await env.call("rename_tag", ["from": "many", "to": "few"])
        #expect(result.isError && result.text.contains("limit"), "\(result.text)")
        #expect(try env.text("A.md") == "#many\n")
    }

    @Test func tagToolsOnlyProposeInProposalMode() async throws {
        let env = try await WriteEnv(proposals: true)
        try env.env.write("N.md", "#a\n")
        let result = await env.call("rename_tag", ["from": "a", "to": "b"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"]?.stringValue == "proposed")
        #expect(try env.text("N.md") == "#a\n")
    }

    // MARK: create_folder

    @Test func createFolderMakesParentsAndIsRepeatable() async throws {
        let env = try await WriteEnv()
        let result = await env.call("create_folder", ["path": "New/Deep/Folder"])
        #expect(!result.isError, "\(result.text)")
        var isDirectory: ObjCBool = false
        #expect(
            FileManager.default.fileExists(
                atPath: env.root.appendingPathComponent("New/Deep/Folder").path, isDirectory: &isDirectory))
        #expect(isDirectory.boolValue)
        let again = await env.call("create_folder", ["path": "new/deep/folder"])
        #expect(again.data?["outcome"]?.stringValue == "unchanged", "\(again.text)")
        try env.env.write("File.md", "x\n")
        let clash = await env.call("create_folder", ["path": "File.md"])
        #expect(clash.isError)
        #expect((await env.call("create_folder", ["path": "../escape"])).isError)
        #expect((await env.call("create_folder", ["path": "Resources/Inside"])).isError)
    }

    @Test func createFolderIsRefusedInAProtectedFolder() async throws {
        let env = try await WriteEnv(prepare: { root in
            try protectFolder("Vault")(root)
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Vault"), withIntermediateDirectories: true)
        })
        let result = await env.call("create_folder", ["path": "Vault/Sub"])
        #expect(result.isError && result.text.contains("protected"), "\(result.text)")
        #expect(!env.exists("Vault/Sub"))
    }

    @Test func folderToolsRespectPatternsThatIgnoreOnlyFolders() async throws {
        let env = try await WriteEnv(ignore: IgnoreRules(patterns: ["Private/"]))
        try FileManager.default.createDirectory(
            at: env.root.appendingPathComponent("Private"), withIntermediateDirectories: true)
        let created = await env.call("create_folder", ["path": "Deep/Private"])
        #expect(created.isError, "\(created.text)")
        #expect(!env.exists("Deep/Private"))
        let deleted = await env.call("delete_folder", ["path": "Private"])
        #expect(deleted.isError, "\(deleted.text)")
        #expect(env.exists("Private"))
    }

    // MARK: delete_folder

    @Test func deleteFolderTrashesEverythingAfterKeepingTheNotes() async throws {
        let env = try await WriteEnv()
        try env.env.write("Gone/One.md", "One text\n")
        try env.env.write("Gone/Sub/Two.md", "Two text\n")
        try env.env.write("Gone/Sub/data.bin", "bytes")
        try env.env.write("Stays.md", "Link [[One]] and [[Two]]\n")
        try await env.env.sync()
        let result = await env.call("delete_folder", ["path": "Gone"])
        #expect(!result.isError, "\(result.text)")
        #expect(!env.exists("Gone"))
        #expect(result.data?["notes"]?.intValue == 2 && result.data?["files"]?.intValue == 1)
        #expect(result.data?["trashed"]?.boolValue == true)
        #expect(result.data?["brokenLinkNotes"]?.intValue == 1, "\(result.text)")
        #expect(Set(env.history.versions.map(\.path)) == ["Gone/One.md", "Gone/Sub/Two.md"])
        #expect(
            env.history.versions.first { $0.path == "Gone/One.md" }.flatMap { String(data: $0.data, encoding: .utf8) }
                == "One text\n")
        let trash = try env.env.vault.listTrash()
        #expect(trash.contains { $0.path.contains("Gone") })
        #expect(env.audit.entries.last?.tool == "delete_folder")
    }

    @Test func deleteFolderRefusesLockedNotesProtectedAndExcludedPlaces() async throws {
        let env = try await WriteEnv(
            excluded: ["Resources", "Mixed/Resources"],
            prepare: { root in
                try protectFolder("Safe")(root)
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent("Safe"), withIntermediateDirectories: true)
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent("Holder/Safe"), withIntermediateDirectories: true)
            })
        try env.env.write("Locked/Note.md", "x\n")
        try Self.lockPayload.write(to: env.root.appendingPathComponent("Locked/Secret.md.n62lock"))
        try env.env.write("Mixed/Resources/Hidden.md", "y\n")
        try env.env.write("Mixed/Note.md", "x\n")
        for path in ["Locked", "Mixed", "Safe", "Missing", "Resources", ".note62", ""] {
            let result = await env.call("delete_folder", ["path": .string(path)])
            #expect(result.isError, "\(path)")
        }
        #expect(env.exists("Locked/Note.md") && env.exists("Mixed/Note.md") && env.history.versions.isEmpty)
    }

    @Test func deleteFolderWithFilesIsRefusedInAVaultWithLockedNotes() async throws {
        let env = try await WriteEnv()
        try env.env.write("Pics/a.png", "png")
        try Self.lockPayload.write(to: env.root.appendingPathComponent("Secret.md.n62lock"))
        let result = await env.call("delete_folder", ["path": "Pics"])
        #expect(result.isError && result.text.contains("locked notes"), "\(result.text)")
        #expect(env.exists("Pics/a.png"))
    }

    @Test func deleteFolderWithFilesChecksLockedNotesAgainWhenItWrites() async throws {
        let env = try await WriteEnv()
        try env.env.write("Pics/One.md", "One\n")
        try env.env.write("Pics/a.png", "png")
        let root = env.root
        // A locked note arrives (e.g. by sync) while the call keeps the text of the notes.
        env.history.onPreserve { _ in
            try? Self.lockPayload.write(to: root.appendingPathComponent("Secret.md.n62lock"))
        }
        let result = await env.call("delete_folder", ["path": "Pics"])
        #expect(result.isError && result.text.contains("locked notes"), "\(result.text)")
        #expect(env.exists("Pics/a.png") && env.exists("Pics/One.md"))
    }

    @Test func deleteFolderStopsWhenTheHistoryCannotKeepTheNotes() async throws {
        let env = try await WriteEnv()
        try env.env.write("Gone/One.md", "One\n")
        env.history.fails = true
        let result = await env.call("delete_folder", ["path": "Gone"])
        #expect(result.isError && result.text.contains("history"), "\(result.text)")
        #expect(env.exists("Gone/One.md"))
    }

    @Test func deleteFolderDoesNotTakeANoteThatChangedMeanwhile() async throws {
        let env = try await WriteEnv()
        try env.env.write("Gone/One.md", "One\n")
        let root = env.root
        env.history.onPreserve { _ in
            try? Data("Changed meanwhile\n".utf8).write(to: root.appendingPathComponent("Gone/One.md"))
        }
        let result = await env.call("delete_folder", ["path": "Gone"])
        #expect(result.isError && result.text.contains("changed"), "\(result.text)")
        #expect(try env.text("Gone/One.md") == "Changed meanwhile\n")
        #expect(env.audit.entries.last?.outcome == .conflict)
    }

    @Test func deleteFolderDoesNotTakeANoteThatArrivedMeanwhile() async throws {
        let env = try await WriteEnv()
        try env.env.write("Gone/One.md", "One\n")
        let root = env.root
        env.history.onPreserve { _ in
            try? Data("New\n".utf8).write(to: root.appendingPathComponent("Gone/Arrived.md"))
        }
        let result = await env.call("delete_folder", ["path": "Gone"])
        #expect(result.isError, "\(result.text)")
        #expect(env.exists("Gone/Arrived.md") && env.exists("Gone/One.md"))
    }

    @Test func renameTagProtectsTheVersionsOfEarlierNotes() async throws {
        let env = try await WriteEnv()
        try env.env.write("A.md", "#t\n")
        try env.env.write("B.md", "#t\n")
        let result = await env.call("rename_tag", ["from": "t", "to": "u"])
        #expect(!result.isError, "\(result.text)")
        #expect(env.history.protectedLists.map(\.count) == [0, 1])
    }

    @Test func folderToolsOnlyProposeInProposalMode() async throws {
        let env = try await WriteEnv(proposals: true)
        try env.env.write("Gone/One.md", "One\n")
        let deleted = await env.call("delete_folder", ["path": "Gone"])
        #expect(deleted.data?["outcome"]?.stringValue == "proposed", "\(deleted.text)")
        let created = await env.call("create_folder", ["path": "Made"])
        #expect(created.data?["outcome"]?.stringValue == "proposed", "\(created.text)")
        #expect(env.exists("Gone/One.md") && !env.exists("Made"))
    }
}

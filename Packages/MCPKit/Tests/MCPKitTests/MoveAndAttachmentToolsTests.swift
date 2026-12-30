import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// `move_folder`, `move_file` and `write_attachment` (docs/08, #681 part 5).
@Suite("Write tools: moving folders and files, attachments", .serialized, .timeLimit(.minutes(1)))
struct MoveAndAttachmentToolsTests {
    private static let lockPayload = Data("N62LOCK 1\n{}\nAAAA\n".utf8)

    private func protectFolder(_ name: String) -> (URL) throws -> Void {
        { root in
            let markers = root.appendingPathComponent(".note62/locked-folders")
            try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            try Data(#"{"version":1,"path":"\#(name)"}"#.utf8).write(to: markers.appendingPathComponent("x.json"))
        }
    }

    private func base64(_ text: String) -> JSONValue { .string(Data(text.utf8).base64EncodedString()) }

    // MARK: move_folder

    @Test func moveFolderMovesEverythingAndFixesLinks() async throws {
        let env = try await WriteEnv()
        try env.env.write("Old/One.md", "One text\n")
        try env.env.write("Old/Sub/Two.md", "Two text\n")
        try env.env.write("Old/Sub/data.bin", "bytes")
        try env.env.write("Stays.md", "See [one](Old/One.md) and [[Two]].\n")
        try await env.env.sync()
        let result = await env.call("move_folder", ["from": "Old", "to": "Archive/New"])
        #expect(!result.isError, "\(result.text)")
        #expect(!env.exists("Old"))
        #expect(try env.text("Archive/New/One.md") == "One text\n")
        #expect(try env.text("Archive/New/Sub/data.bin") == "bytes")
        #expect(try env.text("Stays.md").contains("(Archive/New/One.md)"))
        #expect(try env.text("Stays.md").contains("[[Two]]"))
        #expect(result.data?["notes"]?.intValue == 2 && result.data?["files"]?.intValue == 1)
        #expect(result.data?["updatedLinks"]?.intValue == 1, "\(result.text)")
        // The note that was rewritten has its old text in the history.
        #expect(env.history.versions.map(\.path) == ["Stays.md"])
        let entry = try #require(env.audit.entries.last)
        #expect(entry.tool == "move_folder" && entry.path == "Old" && entry.destination == "Archive/New")
        #expect(!env.auditText.contains("One text"))
    }

    /// #1541: no window sees a move of the server, the settings of the vault follow it all the same.
    @Test func moveFolderTakesTheSettingOfTheTemplatesAlong() async throws {
        let env = try await WriteEnv()
        try env.env.write("Templates/Daily.md", "# {{title}}\n")
        try env.env.write(".note62/settings.json", #"{"dailyTemplate": "Templates/Daily.md"}"#)
        try await env.env.sync()
        let result = await env.call("move_folder", ["from": "Templates", "to": "Areas/Forms"])
        #expect(!result.isError, "\(result.text)")
        let settings = VaultSettings(json: Data(try env.text(".note62/settings.json").utf8))
        #expect(settings.templatesFolder == "Areas/Forms")
        #expect(settings.dailyTemplate == "Areas/Forms/Daily.md")
    }

    @Test func moveFolderCanRenameAndKeepLinksWhenAsked() async throws {
        let env = try await WriteEnv()
        try env.env.write("Old/One.md", "One text\n")
        try env.env.write("Stays.md", "See [one](Old/One.md)\n")
        try await env.env.sync()
        let result = await env.call("move_folder", ["from": "old", "to": "Renamed", "update_links": false])
        #expect(!result.isError, "\(result.text)")
        #expect(env.exists("Renamed/One.md") && !env.exists("Old"))
        #expect(try env.text("Stays.md") == "See [one](Old/One.md)\n")
        #expect(env.history.versions.isEmpty)
    }

    @Test func moveFolderRefusesWhatIsNotAllowed() async throws {
        let env = try await WriteEnv(
            excluded: ["Resources", "Mixed/Resources"],
            prepare: { root in
                try protectFolder("Safe")(root)
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent("Safe"), withIntermediateDirectories: true)
            })
        try env.env.write("Locked/Note.md", "x\n")
        try Self.lockPayload.write(to: env.root.appendingPathComponent("Locked/Secret.md.n62lock"))
        try env.env.write("Mixed/Resources/Hidden.md", "y\n")
        try env.env.write("Mixed/Note.md", "x\n")
        try env.env.write("Plain/Note.md", "x\n")
        try env.env.write("Taken/Note.md", "x\n")
        let cases: [(String, String)] = [
            ("Locked", "Elsewhere"), ("Mixed", "Elsewhere"), ("Safe", "Elsewhere"), ("Plain", "Safe/Plain"),
            ("Plain", "Plain/Inside"), ("Plain", "Taken"), ("Plain", "Plain"), ("Missing", "Elsewhere"),
            ("Plain", "Resources/Plain"), ("Plain", ".note62/Plain"), ("", "Elsewhere"), ("Plain", ""),
        ]
        for (from, to) in cases {
            let result = await env.call("move_folder", ["from": .string(from), "to": .string(to)])
            #expect(result.isError, "\(from) -> \(to)")
        }
        #expect(env.exists("Locked/Note.md") && env.exists("Mixed/Note.md") && env.exists("Plain/Note.md"))
        #expect(env.history.versions.isEmpty)
    }

    @Test func moveFolderWithFilesIsRefusedInAVaultWithLockedNotes() async throws {
        let env = try await WriteEnv()
        try env.env.write("Pics/a.png", "png")
        try Self.lockPayload.write(to: env.root.appendingPathComponent("Secret.md.n62lock"))
        let result = await env.call("move_folder", ["from": "Pics", "to": "Images"])
        #expect(result.isError && result.text.contains("locked notes"), "\(result.text)")
        #expect(env.exists("Pics/a.png") && !env.exists("Images"))
    }

    @Test func moveFolderChecksLockedNotesAgainWhenItWrites() async throws {
        let env = try await WriteEnv()
        try env.env.write("Pics/a.png", "png")
        try env.env.write("Pics/One.md", "One\n")
        try env.env.write("Stays.md", "See [one](Pics/One.md)\n")
        try await env.env.sync()
        let root = env.root
        // A locked note arrives (e.g. by sync) while the call keeps the text of the note it rewrites.
        env.history.onPreserve { _ in
            try? Self.lockPayload.write(to: root.appendingPathComponent("Secret.md.n62lock"))
        }
        let result = await env.call("move_folder", ["from": "Pics", "to": "Images"])
        #expect(result.isError && result.text.contains("locked notes"), "\(result.text)")
        #expect(env.exists("Pics/a.png") && !env.exists("Images"))
        #expect(try env.text("Stays.md") == "See [one](Pics/One.md)\n")
    }

    @Test func moveFolderDoesNotMoveANoteThatArrivedMeanwhile() async throws {
        let env = try await WriteEnv()
        try env.env.write("Old/One.md", "One\n")
        try env.env.write("Stays.md", "See [one](Old/One.md)\n")
        try await env.env.sync()
        let root = env.root
        env.history.onPreserve { _ in
            try? Self.lockPayload.write(to: root.appendingPathComponent("Old/Late.md.n62lock"))
        }
        let result = await env.call("move_folder", ["from": "Old", "to": "New"])
        #expect(result.isError, "\(result.text)")
        #expect(env.exists("Old/One.md") && !env.exists("New"))
    }

    @Test func moveFolderInProposalsModeChangesNothing() async throws {
        let env = try await WriteEnv(proposals: true)
        try env.env.write("Old/One.md", "One\n")
        try await env.env.sync()
        let result = await env.call("move_folder", ["from": "Old", "to": "New"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"]?.stringValue == "proposed")
        #expect(env.exists("Old/One.md") && !env.exists("New"))
    }

    // MARK: move_file

    @Test func moveFileMovesAnAttachmentAndFixesTheLinks() async throws {
        let env = try await WriteEnv()
        try env.env.write("Pics/a.png", "png")
        try env.env.write("Page.md", "![](Pics/a.png) and ![[a.png]]\n")
        try await env.env.sync()
        let result = await env.call("move_file", ["from": "Pics/a.png", "to": "Images/b.png"])
        #expect(!result.isError, "\(result.text)")
        #expect(!env.exists("Pics/a.png"))
        #expect(try env.text("Images/b.png") == "png")
        #expect(try env.text("Page.md").contains("(Images/b.png)"))
        #expect(env.history.versions.map(\.path) == ["Page.md"])
        let entry = try #require(env.audit.entries.last)
        #expect(entry.tool == "move_file" && entry.destination == "Images/b.png")
    }

    @Test func moveFileRefusesNotesFoldersAndTakenNames() async throws {
        let env = try await WriteEnv()
        try env.env.write("Pics/a.png", "png")
        try env.env.write("Pics/b.png", "other")
        try env.env.write("Note.md", "x\n")
        try Self.lockPayload.write(to: env.root.appendingPathComponent("Pics/c.png.n62lock"))
        let cases: [(String, String)] = [
            ("Note.md", "Other.md"), ("Pics", "Images"), ("Pics/a.png", "Pics/b.png"), ("Pics/a.png", "Pics/a.md"),
            ("Pics/c.png.n62lock", "Pics/d.png.n62lock"), ("Pics/c.png", "Pics/d.png"), ("Pics/none.png", "x.png"),
            ("Pics/a.png", "Pics/a.png"), ("Pics/a.png", ".note62/a.png"),
        ]
        for (from, to) in cases {
            let result = await env.call("move_file", ["from": .string(from), "to": .string(to)])
            #expect(result.isError, "\(from) -> \(to)")
        }
        #expect(env.exists("Pics/a.png") && env.exists("Pics/b.png"))
    }

    @Test func moveFileIsRefusedInAVaultWithLockedNotes() async throws {
        let env = try await WriteEnv()
        try env.env.write("Pics/a.png", "png")
        try Self.lockPayload.write(to: env.root.appendingPathComponent("Secret.md.n62lock"))
        let result = await env.call("move_file", ["from": "Pics/a.png", "to": "Pics/b.png"])
        #expect(result.isError && result.text.contains("locked notes"), "\(result.text)")
        #expect(env.exists("Pics/a.png"))
    }

    @Test func moveFileChecksLockedNotesAgainWhenItWrites() async throws {
        let env = try await WriteEnv()
        try env.env.write("Pics/a.png", "png")
        try env.env.write("Page.md", "![](Pics/a.png)\n")
        try await env.env.sync()
        let root = env.root
        env.history.onPreserve { _ in
            try? Self.lockPayload.write(to: root.appendingPathComponent("Secret.md.n62lock"))
        }
        let result = await env.call("move_file", ["from": "Pics/a.png", "to": "Images/a.png"])
        #expect(result.isError && result.text.contains("locked notes"), "\(result.text)")
        #expect(env.exists("Pics/a.png") && !env.exists("Images"))
    }

    // MARK: write_attachment

    @Test func writeAttachmentStoresTheFileNextToTheNoteWithAUniqueName() async throws {
        let env = try await WriteEnv()
        try env.env.write("Projects/Plan.md", "Plan\n")
        let first = await env.call(
            "write_attachment", ["name": "Pic.PNG", "data_base64": base64("pixels"), "note": "Projects/Plan.md"])
        #expect(!first.isError, "\(first.text)")
        let path = try #require(first.data?["path"]?.stringValue)
        #expect(path.hasPrefix("Projects/attachments/Pic-2026-12-10-") && path.hasSuffix(".png"), "\(path)")
        #expect(try env.text(path) == "pixels")
        #expect(first.data?["bytes"]?.intValue == 6)
        #expect(first.data?["link"]?.stringValue == "![[\(VaultPath.name(of: path))]]")
        // The same name in the same minute, even in another folder, gets a number.
        let second = await env.call("write_attachment", ["name": "Pic.png", "data_base64": base64("more")])
        let other = try #require(second.data?["path"]?.stringValue)
        #expect(other.hasPrefix("attachments/Pic-2026-12-10-") && other.hasSuffix("-2.png"), "\(other)")
        let entry = try #require(env.audit.entries.last)
        #expect(entry.tool == "write_attachment" && entry.outcome == .applied)
        #expect(!env.auditText.contains(base64("pixels").stringValue ?? "?"))
    }

    @Test func writeAttachmentCleansTheNameAndRefusesWhatIsNotAnAttachment() async throws {
        let env = try await WriteEnv(configure: { $0.maxAttachmentBytes = 10 })
        let clean = await env.call("write_attachment", ["name": "a[b]#c|d.jpg", "data_base64": base64("x")])
        #expect(!clean.isError, "\(clean.text)")
        #expect(clean.data?["path"]?.stringValue?.hasPrefix("attachments/abcd-") == true)
        let bad: [[String: JSONValue]] = [
            ["name": "note.md", "data_base64": base64("x")],
            ["name": "noext", "data_base64": base64("x")],
            ["name": ".hidden", "data_base64": base64("x")],
            ["name": "a.png", "data_base64": "!!!not base64"],
            ["name": "a.png", "data_base64": ""],
            ["name": "a.png", "data_base64": base64("0123456789ab")],
            ["name": "a.png", "data_base64": base64("x"), "note": "Missing.md"],
            ["name": "a.png", "data_base64": base64("x"), "note": "Resources/Hidden.md"],
            ["name": "a.png", "data_base64": base64("x"), "extra": "1"],
        ]
        for arguments in bad {
            let result = await env.call("write_attachment", arguments)
            #expect(result.isError, "\(arguments)")
        }
        #expect(!env.exists("attachments/a.png"))
    }

    @Test func writeAttachmentRefusesProtectedFoldersAndLockedNotes() async throws {
        let env = try await WriteEnv(prepare: { root in
            try protectFolder("Safe")(root)
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("Safe"), withIntermediateDirectories: true)
        })
        try env.env.write("Safe/Note.md", "x\n")
        try Self.lockPayload.write(to: env.root.appendingPathComponent("Secret.md.n62lock"))
        for note in ["Safe/Note.md", "Secret.md"] {
            let result = await env.call(
                "write_attachment", ["name": "a.png", "data_base64": base64("x"), "note": .string(note)])
            #expect(result.isError, "\(note)")
        }
        #expect(!env.exists("Safe/attachments"))
    }

    @Test func writeAttachmentIsRefusedInProposalsMode() async throws {
        let env = try await WriteEnv(proposals: true)
        let folder = env.root.appendingPathComponent("attachments").path
        let before = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        let result = await env.call("write_attachment", ["name": "a.png", "data_base64": base64("x")])
        #expect(result.isError && result.text.contains("proposes"), "\(result.text)")
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []) == before)
        #expect(env.audit.entries.last?.outcome == .refused)
    }

    private struct BeforeWork: WriteSerializer {
        let act: @Sendable () -> Void
        func exclusively<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
            act()
            return try work()
        }
    }

    @Test func writeAttachmentChecksTheNoteAgainWhenItWrites() async throws {
        let root = Locked<URL?>(nil)
        let env = try await WriteEnv(
            serializer: BeforeWork {
                // The note is locked while the call waits for its turn.
                guard let url = root.value else { return }
                try? FileManager.default.removeItem(at: url.appendingPathComponent("Projects/Plan.md"))
                try? Self.lockPayload.write(to: url.appendingPathComponent("Projects/Plan.md.n62lock"))
            })
        try env.env.write("Projects/Plan.md", "Plan\n")
        root.value = env.root
        let result = await env.call(
            "write_attachment", ["name": "a.png", "data_base64": base64("x"), "note": "Projects/Plan.md"])
        #expect(result.isError, "\(result.text)")
        #expect(!env.exists("Projects/attachments"))
    }

    @Test func moveFolderChecksTheNewPathOfEverythingInIt() async throws {
        let env = try await WriteEnv(ignore: IgnoreRules(patterns: ["New/Sub/"]))
        try env.env.write("Old/Sub/Note.md", "x\n")
        try env.env.write("Old/Fine.md", "y\n")
        let result = await env.call("move_folder", ["from": "Old", "to": "New"])
        #expect(result.isError, "\(result.text)")
        #expect(env.exists("Old/Fine.md") && !env.exists("New"))
    }
}

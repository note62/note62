import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// `delete_note` and `delete_file`: the item goes to the trash of the vault (restorable like a delete in the app),
/// never for good, and under the rules of the other write tools.
@Suite("Write tools: delete")
struct DeleteToolsTests {
    private static let servis = "Projects/Kolo/Servis kola.md"
    private static let daily = "Daily/2026/2026-12-10.md"
    private static let used = "attachments/Pohled zepředu-2026-12-02-0815.png"
    private static let unused = "attachments/Nepouzita-2026-10-01-0800.png"
    private static let lockPayload = Data("N62LOCK 1\n{}\nAAAA\n".utf8)

    private func protectFolder(_ name: String) -> (URL) throws -> Void {
        { root in
            let markers = root.appendingPathComponent(".note62/locked-folders")
            try FileManager.default.createDirectory(at: markers, withIntermediateDirectories: true)
            try Data(#"{"version":1,"path":"\#(name)"}"#.utf8).write(to: markers.appendingPathComponent("x.json"))
        }
    }

    /// The call is refused by the tool itself (it is in the audit log as a refusal, so it is not "unknown tool").
    private func expectRefused(
        _ env: WriteEnv, _ tool: String, _ path: String, _ message: String? = nil,
        outcome: WriteOutcome = .refused, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let result = await env.call(tool, ["path": .string(path)])
        #expect(result.isError, "\(tool) \(path)", sourceLocation: sourceLocation)
        #expect(
            env.audit.entries.last?.tool == tool && env.audit.entries.last?.outcome == outcome, "\(tool) \(path)",
            sourceLocation: sourceLocation)
        if let message { #expect(result.text.contains(message), "\(result.text)", sourceLocation: sourceLocation) }
    }

    // MARK: delete_note

    @Test func movesANoteToTheTrashAndItIsRestoredLikeInTheApp() async throws {
        let env = try await WriteEnv()
        let original = try env.text(Self.servis)
        let daily = try env.text(Self.daily)
        let result = await env.call("delete_note", ["path": "Projects/Kolo/Servis kola.md"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"]?.stringValue == "applied")
        #expect(result.data?["trashed"]?.boolValue == true)
        #expect(!env.exists(Self.servis))
        // In the trash of the vault, which the app lists and restores from; nothing is deleted for good.
        let entry = try #require(env.env.vault.listTrash().first { $0.path.hasSuffix("Servis kola.md") })
        #expect(entry.path.hasPrefix(".trash/"))
        #expect(try String(contentsOf: env.root.appendingPathComponent(entry.path), encoding: .utf8) == original)
        // The links in other notes are not rewritten, and the result counts them.
        #expect(try env.text(Self.daily) == daily)
        #expect((result.data?["brokenLinks"]?.intValue ?? 0) >= 1)
        #expect((result.data?["brokenLinkNotes"]?.intValue ?? 0) >= 1)
        let linking = result.data?["linkingNotes"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(linking.contains(Self.daily))
        // History and audit log like the other write tools; the log names the place in the trash, not the text.
        let version = try #require(env.history.versions.first { $0.path == Self.servis })
        #expect(version.tool == "delete_note" && String(bytes: version.data, encoding: .utf8) == original)
        #expect(result.data?["version"]?.stringValue == version.id)
        let logged = try #require(env.audit.entries.last)
        #expect(logged.tool == "delete_note" && logged.outcome == .applied && logged.path == Self.servis)
        #expect(logged.destination == entry.path && logged.version == version.id)
        #expect(!env.auditText.contains("prodloužený"))
        // Restore: the same call as the app makes.
        try env.env.vault.restoreFromTrash(entry.path, to: Self.servis)
        #expect(try env.text(Self.servis) == original)
        try await env.env.sync()
        let read = await env.call("read_note", ["path": .string(Self.servis)])
        #expect(!read.isError)
    }

    @Test func aDeletedNoteIsGoneFromTheIndexAndTheOtherNotesKeepTheirLinks() async throws {
        let env = try await WriteEnv()
        _ = await env.call("delete_note", ["path": .string(Self.servis)])
        try await env.env.sync()
        #expect((await env.call("read_note", ["path": .string(Self.servis)])).isError)
        let hits = await env.call("search_notes", ["query": "Servis kola"])
        #expect(!hits.paths.contains(Self.servis))
    }

    @Test func reportsNoBrokenLinksForANoteNobodyLinksTo() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Data("Osamělá\n".utf8).write(to: root.appendingPathComponent("Osamela.md"))
        })
        let result = await env.call("delete_note", ["path": "Osamela.md"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["brokenLinks"]?.intValue == 0)
        #expect(result.data?["brokenLinkNotes"]?.intValue == 0)
        #expect(result.data?["warning"] == nil)
    }

    @Test func refusesALockedNote() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Self.lockPayload.write(to: root.appendingPathComponent("Tajná.md.n62lock"))
            try Data("plain\n".utf8).write(to: root.appendingPathComponent("Tajná.md"))
        })
        for path in ["Tajná.md", "tajná.md", "Tajná.md.n62lock"] {
            await expectRefused(env, "delete_note", path)
        }
        #expect(env.exists("Tajná.md.n62lock") && env.exists("Tajná.md"))
        #expect(try env.env.vault.listTrash().isEmpty)
        #expect(env.history.versions.isEmpty)
    }

    @Test func refusesANoteWhoseFileCarriesALockedPayload() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Self.lockPayload.write(to: root.appendingPathComponent("Podvrh.md"))
        })
        await expectRefused(env, "delete_note", "Podvrh.md")
        #expect(env.exists("Podvrh.md"))
    }

    @Test func refusesAnExcludedFolderInAnyLetterCase() async throws {
        let env = try await WriteEnv()
        let names = ["Resources/Verze 1.2 návrhu.md", "resources/verze 1.2 návrhu.md", "RESOURCES/Verze 1.2 návrhu.md"]
        for path in names {
            await expectRefused(env, "delete_note", path)
        }
        #expect(env.exists("Resources/Verze 1.2 návrhu.md"))
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func refusesAProtectedFolderInAnyLetterCase() async throws {
        let env = try await WriteEnv(prepare: protectFolder("Areas"))
        for path in ["Areas/Sport.md", "areas/sport.md", "AREAS/Sport.md"] {
            await expectRefused(env, "delete_note", path)
        }
        let protected = await env.call("delete_note", ["path": "areas/Sport.md"])
        #expect(protected.text.contains("protected"))
        #expect(env.exists("Areas/Sport.md"))
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func refusesTheMetadataFolderAndTheTrash() async throws {
        let env = try await WriteEnv(prepare: { root in
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(".note62"), withIntermediateDirectories: true)
            try Data("x\n".utf8).write(to: root.appendingPathComponent(".note62/Poznamka.md"))
        })
        for path in [".note62/Poznamka.md", ".NOTE62/Poznamka.md", ".trash/Poznamka.md"] {
            await expectRefused(env, "delete_note", path)
        }
        await expectRefused(env, "delete_file", ".note62/Poznamka.md")
        #expect(env.exists(".note62/Poznamka.md"))
    }

    @Test func refusesPathsThatAreNotNotes() async throws {
        let env = try await WriteEnv()
        for path in ["", "/Uvod.md", "../Uvod.md", "Areas/../Uvod.md", "Areas\\Sport.md", "Uvod.txt", "Areas"] {
            await expectRefused(env, "delete_note", path)
        }
        #expect(env.exists("Uvod.md") && env.exists("Areas/Sport.md"))
    }

    @Test func aMissingNoteIsAnError() async throws {
        let env = try await WriteEnv()
        await expectRefused(env, "delete_note", "Nic/Neni.md", "not found")
        #expect(try env.env.vault.listTrash().isEmpty)
        // The refusal is in the audit log.
        #expect(env.audit.entries.last?.outcome == .refused && env.audit.entries.last?.tool == "delete_note")
    }

    @Test func doesNotFollowSymbolicLinks() async throws {
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("venku\n".utf8).write(to: outside.appendingPathComponent("Cizi.md"))
        defer { try? FileManager.default.removeItem(at: outside) }
        let env = try await WriteEnv(prepare: { root in
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("Odkaz.md"), withDestinationURL: root.appendingPathComponent("Uvod.md"))
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("Slozka"), withDestinationURL: outside)
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("Odkaz.png"),
                withDestinationURL: root.appendingPathComponent(Self.unused))
        })
        for path in ["Odkaz.md", "Slozka/Cizi.md"] {
            await expectRefused(env, "delete_note", path)
        }
        #expect(!env.auditText.contains(outside.path))
        await expectRefused(env, "delete_file", "Slozka/Cizi.md")
        await expectRefused(env, "delete_file", "Odkaz.png")
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: env.root.path + "/Odkaz.png")) != nil)
        #expect(env.exists(Self.unused))
        #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("Cizi.md").path))
        #expect(env.exists("Uvod.md"))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: env.root.path + "/Odkaz.md")) != nil)
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func inProposalsModeNothingIsDeleted() async throws {
        let env = try await WriteEnv(proposals: true)
        let result = await env.call("delete_note", ["path": .string(Self.servis)])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"]?.stringValue == "proposed")
        #expect(env.exists(Self.servis))
        #expect(try env.env.vault.listTrash().isEmpty)
        #expect(env.history.versions.isEmpty)
        let proposal = try #require(result.data?["proposal"]?.stringValue)
        let text = try env.text(proposal)
        #expect(text.contains("tool: delete_note") && text.contains("status: pending") && text.contains(Self.servis))
        let logged = try #require(env.audit.entries.last)
        #expect(logged.outcome == .proposed && logged.proposal == proposal)
        let file = await env.call("delete_file", ["path": .string(Self.unused)])
        #expect(file.data?["outcome"]?.stringValue == "proposed")
        #expect(env.exists(Self.unused))
    }

    @Test func aNoteChangedMeanwhileIsNotDeleted() async throws {
        let env = try await WriteEnv()
        let root = env.root
        // Somebody else writes to the note each time its text is being kept: the delete gives up, nothing is lost.
        env.history.onPreserve { path in
            guard let handle = try? FileHandle(forWritingTo: root.appendingPathComponent(path)) else { return }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("\nnová řádka \(UUID().uuidString)\n".utf8))
            try? handle.close()
        }
        await expectRefused(env, "delete_note", "Uvod.md", "changed", outcome: .conflict)
        #expect(env.exists("Uvod.md"))
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func aNoteChangedOnceMeanwhileIsNotDeletedOnTheStrengthOfItsNewText() async throws {
        let env = try await WriteEnv()
        let root = env.root
        let changed = OnceFlag()
        env.history.onPreserve { path in
            guard changed.first(), let handle = try? FileHandle(forWritingTo: root.appendingPathComponent(path))
            else { return }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("\nnový text\n".utf8))
            try? handle.close()
        }
        await expectRefused(env, "delete_note", "Uvod.md", "changed", outcome: .conflict)
        #expect(try env.text("Uvod.md").contains("nový text"))
        #expect(try env.env.vault.listTrash().isEmpty)
        #expect(env.history.versions.count == 1)
    }

    @Test func aNoteReplacedByAFolderWhileTheCallWaitedIsNotMoved() async throws {
        let box = RootBox()
        let swapper = SwappingSerializer { try box.swapForFolder("Uvod.md") }
        let env = try await WriteEnv(prepare: { box.root = $0 }, serializer: swapper)
        await expectRefused(env, "delete_note", "Uvod.md", "folder")
        #expect(env.isFolder("Uvod.md") && env.exists("Uvod.md/dite.md"))
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func aFileReplacedByAFolderWhileTheCallWaitedIsNotMoved() async throws {
        let box = RootBox()
        let swapper = SwappingSerializer { try box.swapForFolder(Self.unused) }
        let env = try await WriteEnv(prepare: { box.root = $0 }, serializer: swapper)
        await expectRefused(env, "delete_file", Self.unused, "folder")
        #expect(env.isFolder(Self.unused) && env.exists(Self.unused + "/dite.md"))
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func aNoteLockedWhileItsTextWasBeingKeptIsNotDeletedAndLeavesNoPlainCopy() async throws {
        let env = try await WriteEnv()
        let root = env.root
        env.history.onPreserve { _ in
            try? Self.lockPayload.write(to: root.appendingPathComponent("Uvod.md.n62lock"))
        }
        await expectRefused(env, "delete_note", "Uvod.md", "locked")
        #expect(!env.history.versions.contains { $0.path == "Uvod.md" })
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func doesNotDeleteWithoutHistory() async throws {
        let env = try await WriteEnv()
        env.history.fails = true
        await expectRefused(env, "delete_note", Self.servis)
        #expect(env.exists(Self.servis))
    }

    @Test func doesNotDeleteWhenTheAuditLogCannotBeWritten() async throws {
        let env = try await WriteEnv()
        env.audit.failPrepare = true
        let result = await env.call("delete_note", ["path": .string(Self.servis)])
        #expect(result.isError)
        #expect(result.text.contains("audit log"))
        #expect(env.exists(Self.servis))
    }

    // MARK: delete_file

    @Test func movesAnUnusedAttachmentToTheTrashAndItIsRestored() async throws {
        let env = try await WriteEnv()
        let bytes = try Data(contentsOf: env.root.appendingPathComponent(Self.unused))
        let result = await env.call("delete_file", ["path": .string(Self.unused)])
        #expect(!result.isError, "\(result.text)")
        #expect(result.data?["outcome"]?.stringValue == "applied")
        #expect(result.data?["brokenLinkNotes"]?.intValue == 0)
        #expect(!env.exists(Self.unused))
        let entry = try #require(env.env.vault.listTrash().first { $0.path.hasSuffix("Nepouzita-2026-10-01-0800.png") })
        let logged = try #require(env.audit.entries.last)
        #expect(logged.tool == "delete_file" && logged.path == Self.unused && logged.destination == entry.path)
        try env.env.vault.restoreFromTrash(entry.path, to: Self.unused)
        #expect(try Data(contentsOf: env.root.appendingPathComponent(Self.unused)) == bytes)
    }

    @Test func reportsTheNotesThatEmbedADeletedAttachment() async throws {
        let env = try await WriteEnv()
        let daily = try env.text(Self.daily)
        let result = await env.call("delete_file", ["path": "attachments/Pohled zepředu-2026-12-02-0815.png"])
        #expect(!result.isError, "\(result.text)")
        #expect((result.data?["brokenLinkNotes"]?.intValue ?? 0) >= 1)
        let linking = result.data?["linkingNotes"]?.arrayValue?.compactMap(\.stringValue) ?? []
        #expect(linking.contains(Self.daily))
        #expect(try env.text(Self.daily) == daily)
        #expect(!env.exists(Self.used))
    }

    @Test func aFileIsNotANote() async throws {
        let env = try await WriteEnv()
        await expectRefused(env, "delete_file", "Uvod.md", "delete_note")
        #expect(env.exists("Uvod.md"))
    }

    @Test func doesNotDeleteFolders() async throws {
        let env = try await WriteEnv()
        for tool in ["delete_file", "delete_note"] {
            await expectRefused(env, tool, "attachments")
        }
        #expect(env.exists(Self.unused) && env.exists(Self.used))
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func refusesTheEncryptedFilesOfLockedNotes() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Self.lockPayload.write(to: root.appendingPathComponent("attachments/foto.jpg.n62lock"))
        })
        for path in ["attachments/foto.jpg.n62lock", "attachments/Foto.jpg.N62LOCK", "attachments/foto.jpg"] {
            await expectRefused(env, "delete_file", path)
        }
        #expect(env.exists("attachments/foto.jpg.n62lock"))
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func doesNotDeleteAFileThatALockedNoteMayUse() async throws {
        let env = try await WriteEnv(prepare: { root in
            try Self.lockPayload.write(to: root.appendingPathComponent("Tajná.md.n62lock"))
        })
        await expectRefused(env, "delete_file", Self.unused, "locked notes")
        #expect(env.exists(Self.unused))
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func doesNotDeleteAFileWhenALockedNoteArrivesWhileTheCallWaits() async throws {
        let box = RootBox()
        let swapper = SwappingSerializer {
            guard let root = box.root else { return }
            try Self.lockPayload.write(to: root.appendingPathComponent("Tajná.md.n62lock"))
        }
        let env = try await WriteEnv(prepare: { box.root = $0 }, serializer: swapper)
        await expectRefused(env, "delete_file", Self.unused, "locked notes")
        #expect(env.exists(Self.unused))
        #expect(try env.env.vault.listTrash().isEmpty)
    }

    @Test func doesNotDeleteAFileWhenAFolderIsProtected() async throws {
        let env = try await WriteEnv(prepare: protectFolder("Areas"))
        await expectRefused(env, "delete_file", Self.unused)
        #expect(env.exists(Self.unused))
    }

    @Test func refusesFilesInExcludedAndProtectedFoldersInAnyLetterCase() async throws {
        let env = try await WriteEnv(
            excluded: ["Resources", "attachments"],
            prepare: { root in
                try Data("x".utf8).write(to: root.appendingPathComponent("Resources/bin.dat"))
            })
        for path in [
            "Resources/bin.dat", "resources/BIN.dat", Self.unused, "ATTACHMENTS/Nepouzita-2026-10-01-0800.png",
        ] {
            await expectRefused(env, "delete_file", path)
        }
        #expect(env.exists("Resources/bin.dat") && env.exists(Self.unused))
        let protected = try await WriteEnv(prepare: protectFolder("attachments"))
        await expectRefused(protected, "delete_file", "Attachments/Nepouzita-2026-10-01-0800.png", "protected")
        #expect(protected.exists(Self.unused))
    }

    @Test func aMissingFileIsAnError() async throws {
        let env = try await WriteEnv()
        await expectRefused(env, "delete_file", "attachments/neni.png", "not found")
    }

    @Test func inTheListOfTools() async throws {
        let env = try await WriteEnv()
        let configuration = NoteWriteConfiguration(
            notes: env.env.configuration, history: env.history, audit: env.audit)
        let tools = noteWriteTools(configuration, actor: WriteActor(name: "t"))
        #expect(tools.map(\.name).contains("delete_note") && tools.map(\.name).contains("delete_file"))
        #expect(tools.allSatisfy { !$0.readOnly })
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func first() -> Bool {
        lock.withLock {
            defer { used = true }; return !used
        }
    }
}

private final class RootBox: @unchecked Sendable {
    var root: URL?

    /// The item at `path` becomes a folder with a note in it.
    func swapForFolder(_ path: String) throws {
        guard let url = root?.appendingPathComponent(path) else { return }
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("x\n".utf8).write(to: url.appendingPathComponent("dite.md"))
    }
}

/// Does `swap` right before the first change of files, like somebody else writing while the call waited.
private final class SwappingSerializer: WriteSerializer, @unchecked Sendable {
    private let inner = LocalWriteSerializer()
    private let swap: @Sendable () throws -> Void
    private let flag = OnceFlag()

    init(_ swap: @escaping @Sendable () throws -> Void) { self.swap = swap }

    func exclusively<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        if flag.first() { try swap() }
        return try await inner.exclusively(work)
    }
}

extension WriteEnv {
    fileprivate func isFolder(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &directory)
            && directory.boolValue
    }
}

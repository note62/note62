import Foundation
import Testing
import VaultKit

@testable import MCPKit

/// `AttachmentSlot` (docs/13): the place of a file that comes from outside of a tool call, by the same rules as
/// `write_attachment`.
@Suite("Attachment slot", .serialized, .timeLimit(.minutes(1)))
struct AttachmentSlotTests {
    private func writes(_ env: WriteEnv) -> NoteWriteConfiguration {
        var notes = env.env.configuration
        notes.clock = { WriteEnv.now }
        notes.timeZone = TimeZone(identifier: "Europe/Prague") ?? .gmt
        return NoteWriteConfiguration(notes: notes, history: env.history, audit: env.audit)
    }

    private func slot(
        _ env: WriteEnv, _ name: String = "scan.pdf", note: String? = nil, folder: String? = nil,
        proposals: Bool = false
    ) throws -> AttachmentSlot {
        try AttachmentSlot(
            name: name, note: note, folder: folder, writes: writes(env),
            actor: WriteActor(name: "agent-one", proposalsOnly: proposals))
    }

    private func staged(_ env: WriteEnv, _ text: String = "bytes") throws -> URL {
        let url = env.root.deletingLastPathComponent().appendingPathComponent("staged-\(UUID().uuidString)")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func theFileGoesToTheAttachmentsOfTheNoteTheFolderOrTheVault() async throws {
        let env = try await WriteEnv()
        try env.env.write("Projects/Plan.md", "Plan\n")
        let beside = try await slot(env, note: "Projects/Plan.md").store(movingFrom: staged(env))
        #expect(beside.path.hasPrefix("Projects/attachments/scan-2026-12-10-"), "\(beside.path)")
        #expect(try env.text(beside.path) == "bytes")
        #expect(beside.link == "![[\(VaultPath.name(of: beside.path))]]")
        let inFolder = try await slot(env, folder: "Projects").store(movingFrom: staged(env))
        #expect(inFolder.path.hasPrefix("Projects/attachments/"))
        let atRoot = try await slot(env).store(movingFrom: staged(env))
        #expect(atRoot.path.hasPrefix("attachments/scan-2026-12-10-"), "\(atRoot.path)")
    }

    @Test func aTakenNameGetsANumberAndNothingIsReplaced() async throws {
        let env = try await WriteEnv()
        let first = try await slot(env).store(movingFrom: staged(env, "one"))
        let second = try await slot(env).store(movingFrom: staged(env, "two"))
        #expect(second.path.hasSuffix("-2.pdf"), "\(second.path)")
        #expect(try env.text(first.path) == "one")
        #expect(try env.text(second.path) == "two")
    }

    @Test(arguments: [
        "plain", "note.md", "Note.MD", "note.markdown", "secret.n62lock", "a/b.pdf", "..\\b.pdf", ".pdf", "",
    ])
    func aNameThatIsNotAnAttachmentIsRefused(name: String) async throws {
        let env = try await WriteEnv()
        #expect(throws: ToolError.self) { try slot(env, name) }
    }

    @Test(arguments: [
        "Resources", "resources", ".note62", ".trash", ".note62d", ".hidden", "../outside", "/etc", "No such folder",
    ])
    func aFolderThatIsNotForAgentsIsRefused(folder: String) async throws {
        let env = try await WriteEnv()
        #expect(throws: ToolError.self) { try slot(env, folder: folder) }
    }

    @Test func aProtectedFolderAnExcludedNoteAndBothPlacesAreRefused() async throws {
        let env = try await WriteEnv(prepare: { root in
            let manager = FileManager.default
            let markers = root.appendingPathComponent(".note62/locked-folders")
            try manager.createDirectory(at: markers, withIntermediateDirectories: true)
            try Data(#"{"version":1,"path":"Vault Room"}"#.utf8).write(to: markers.appendingPathComponent("a.json"))
            try manager.createDirectory(
                at: root.appendingPathComponent("Vault Room"), withIntermediateDirectories: true)
        })
        try env.env.write("Resources/Excluded.md", "x\n")
        try env.env.write("Projects/Plan.md", "Plan\n")
        #expect(throws: ToolError.self) { try slot(env, folder: "Vault Room") }
        #expect(throws: ToolError.self) { try slot(env, note: "Resources/Excluded.md") }
        #expect(throws: ToolError.self) { try slot(env, note: "Projects/Missing.md") }
        #expect(throws: ToolError.self) { try slot(env, note: "Projects/Plan.md", folder: "Projects") }
        #expect(throws: ToolError.self) { try slot(env, proposals: true) }
    }

    @Test func aLinkedFolderIsRefusedAlsoWhenItAppearsAfterwards() async throws {
        let env = try await WriteEnv()
        let outside = env.root.deletingLastPathComponent().appendingPathComponent("outside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try env.env.write("Projects/Plan.md", "Plan\n")
        let prepared = try slot(env, folder: "Projects")
        try FileManager.default.createSymbolicLink(
            at: env.root.appendingPathComponent("Projects/attachments"), withDestinationURL: outside)
        let source = try staged(env)
        await #expect(throws: ToolError.self) { try await prepared.store(movingFrom: source) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func aFolderProtectedAfterTheSlotWasMadeIsRefused() async throws {
        let env = try await WriteEnv()
        try env.env.write("Projects/Plan.md", "Plan\n")
        let prepared = try slot(env, folder: "Projects")
        try env.env.write(".note62/locked-folders/a.json", #"{"version":1,"path":"Projects"}"#)
        let source = try staged(env)
        await #expect(throws: ToolError.self) { try await prepared.store(movingFrom: source) }
        #expect(!env.exists("Projects/attachments"))
    }
}

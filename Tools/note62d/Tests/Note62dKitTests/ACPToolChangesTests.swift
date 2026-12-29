import Foundation
import MCPKit
import SyncKit
import Testing
import VaultKit

@testable import Note62dKit

/// The working copy while tools change the vault and the agent changes the copy.
@Suite("the write tools and the copy of the agent")
struct ACPToolChangesTests {
    private static func temporaryFile() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("note62d-tools-\(UUID().uuidString)")
    }

    @Test("an edit the agent makes while the copy is brought up to date stays")
    func editDuringRefresh() async throws {
        let env = try await Env()
        try Env.write(env.root, "Edited.md", "given\n")
        try Env.write(env.root, "Gone.md", "given\n")
        let work = Self.temporaryFile()
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(policy: policy, limits: ACPConfiguration(), workDirectory: work)
        defer { copy.remove() }
        try Env.write(env.root, "Edited.md", "from a tool\n")
        try Env.write(env.root, "Made.md", "from a tool\n")

        copy.refresh(["Edited.md", "Made.md"], maxFileBytes: 1_000) { path in
            try? Env.write(copy.workspace, path, "the agent's\n")
        }

        for path in ["Edited.md", "Made.md"] {
            #expect(try String(contentsOf: copy.url(of: path), encoding: .utf8) == "the agent's\n")
            // Still a change of the agent, which the end of the turn compares with what it was given.
            #expect(copy.pendingChange(at: path) == path)
        }
        #expect(copy.base(of: "Edited.md")?.hash == ContentHash.sha256Hex(Data("given\n".utf8)))
    }

    @Test("tool calls running at once each bring the copy up to date with what they wrote")
    func parallelCalls() async throws {
        let env = try await Env()
        try Env.write(env.root, "First.md", "given\n")
        try Env.write(env.root, "Second.md", "given\n")
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        let changes = ACPToolChanges(copy: copy, maxFileBytes: 1_000, authorized: { true })
        let root = env.root
        // A call that names its file, then takes `before` milliseconds to write it and `after` to answer.
        func tool(_ path: String, before: Int, after: Int) -> MCPTool {
            MCPTool(name: "append_to_note", title: "", description: "", inputSchema: [:], readOnly: false) { _ in
                try changes.willChange(path)
                try await Task.sleep(for: .milliseconds(before))
                try Env.write(root, path, "from a tool\n")
                try await Task.sleep(for: .milliseconds(after))
                return ToolOutput([:])
            }
        }
        let first = changes.wrap(tool("First.md", before: 0, after: 200))
        let second = changes.wrap(tool("Second.md", before: 400, after: 0))

        async let one = first.handler(ToolArguments([:]))
        try await Task.sleep(for: .milliseconds(50))
        async let two = second.handler(ToolArguments([:]))
        _ = try await (one, two)

        for path in ["First.md", "Second.md"] {
            #expect(try String(contentsOf: copy.url(of: path), encoding: .utf8) == "from a tool\n")
        }
    }

    @Test("a change the agent made is found at the path, below it and under another spelling")
    func pendingChanges() async throws {
        let env = try await Env()
        try Env.write(env.root, "Folder/Removed.md", "given\n")
        try Env.write(env.root, "Linked/Note.md", "given\n")
        try Env.write(env.root, "Other.md", "given\n")
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        for path in ["Folder", "Linked", "Other.md"] { #expect(copy.pendingChange(at: path) == nil) }

        try FileManager.default.removeItem(at: copy.url(of: "Folder/Removed.md"))
        #expect(copy.pendingChange(at: "Folder") == "Folder/Removed.md")
        #expect(copy.pendingChange(at: "folder/removed.md") == "Folder/Removed.md")
        try Env.write(copy.workspace, "New/Made.md", "made\n")
        #expect(copy.pendingChange(at: "new/made.md") == "New/Made.md")
        // A link in the place of a folder is not followed.
        try FileManager.default.removeItem(at: copy.url(of: "Linked"))
        try FileManager.default.createSymbolicLink(
            at: copy.url(of: "Linked"), withDestinationURL: env.root.appendingPathComponent("Linked"))
        #expect(copy.pendingChange(at: "Linked/Note.md") == "Linked/Note.md")
        #expect(copy.pendingChange(at: "Other.md") == nil)
    }

    @Test("a folder renamed only in the case of its name is renamed in the copy too", arguments: [false, true])
    func caseOnlyRename(agentFile: Bool) async throws {
        let env = try await Env()
        try Env.write(env.root, "Folder/Note.md", "given\n")
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        // Something of the agent that keeps the old folder from being removed.
        if agentFile { try Env.write(copy.workspace, "Folder/scratch.txt", "mine") }
        try FileManager.default.moveItem(
            at: env.root.appendingPathComponent("Folder"), to: env.root.appendingPathComponent("folder"))

        copy.refresh(["Folder", "folder"], maxFileBytes: 1_000)

        let names = try FileManager.default.contentsOfDirectory(atPath: copy.workspace.path)
        #expect(names.contains("folder"))
        // On a volume that tells the cases apart, the old folder stays with what the agent has in it.
        if !FileManager.default.fileExists(atPath: env.root.appendingPathComponent("Folder").path) {
            #expect(!names.contains("Folder") || agentFile)
        }
        #expect(copy.base(of: "folder/Note.md") != nil)
        #expect(copy.base(of: "Folder/Note.md") == nil)
        #expect(copy.pendingChange(at: "folder") == nil)
    }

    @Test("an edit the agent makes right after a file was put into the copy is seen", arguments: [false, true])
    func editAfterPlacing(replaced: Bool) async throws {
        let env = try await Env()
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        try Env.write(env.root, "Made.md", "from a tool\n")

        // As long as the text of the tool, written into the file or put in its place.
        copy.refresh(
            ["Made.md"], maxFileBytes: 1_000,
            afterPlacing: { path in
                try? Data("the agent's\n".utf8).write(to: copy.url(of: path), options: replaced ? .atomic : [])
            })

        #expect(try String(contentsOf: copy.url(of: "Made.md"), encoding: .utf8) == "the agent's\n")
        #expect(copy.pendingChange(at: "Made.md") == "Made.md")
        let base = try #require(copy.base(of: "Made.md"))
        #expect(base.hash == ContentHash.sha256Hex(Data("from a tool\n".utf8)))
        // The end of the turn compares only the size and the time: they must not be those of the edit.
        let file = try #require(ACPWorkingCopy.fileInfo(copy.url(of: "Made.md")))
        #expect(base.size != file.size || base.changed != file.changed)
    }

    @Test("a folder replaced by a link during the refresh leads nowhere", arguments: [false, true])
    func linkDuringRefresh(removed: Bool) async throws {
        let env = try await Env()
        try Env.write(env.root, "Folder/Note.md", "given\n")
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        // The same text outside of the copy, and an empty folder with the name of one that goes.
        let outside = env.base.appendingPathComponent("outside")
        try Env.write(outside, "Note.md", "given\n")
        if removed {
            try FileManager.default.removeItem(at: env.root.appendingPathComponent("Folder"))
        } else {
            try Env.write(env.root, "Folder/Note.md", "from a tool\n")
            try Env.write(env.root, "Folder/New.md", "from a tool\n")
        }

        copy.refresh(["Folder"], maxFileBytes: 1_000) { _ in
            let folder = copy.url(of: "Folder")
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.createSymbolicLink(at: folder, withDestinationURL: outside)
        }

        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["Note.md"])
        #expect(try String(contentsOf: outside.appendingPathComponent("Note.md"), encoding: .utf8) == "given\n")
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: copy.url(of: "Folder").path) == outside.path)
    }

    @Test("a revoked token stops every write tool")
    func revoked() async throws {
        let env = try await Env()
        let policy = try ACPViewPolicy(vault: try Vault.open(at: env.root), serverExclusions: [])
        let copy = try ACPWorkingCopy(
            policy: policy, limits: ACPConfiguration(), workDirectory: Self.temporaryFile())
        defer { copy.remove() }
        let calls = LineBox()
        let tool = MCPTool(
            name: "empty_trash", title: "", description: "", inputSchema: [:], readOnly: false
        ) { _ in
            calls.add("called")
            return ToolOutput([:])
        }
        let wrapped = ACPToolChanges(copy: copy, maxFileBytes: 1_000, authorized: { false }).wrap(tool)
        await #expect(throws: ToolError.self) { try await wrapped.handler(ToolArguments([:])) }
        #expect(calls.lines.isEmpty)
    }
}

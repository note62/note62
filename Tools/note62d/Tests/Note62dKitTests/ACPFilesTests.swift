import Foundation
import MCPKit
import Testing

@testable import Note62dKit

private extension Env {
    func text(_ path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    /// The vault of the tests with what the agent must not see added to it.
    func addHiddenThings() throws {
        try Env.write(root, "Secret/Plan.md", "# Secret plan\n")
        try Env.write(root, "Work/Notes.md", "# Work\n")
        try Env.write(root, "Locked.md.n62lock", "N62LOCK 1 cipher")
        try Env.write(root, "Twin.md", "# plain leftover\n")
        try Env.write(root, "Twin.md.n62lock", "N62LOCK 1 cipher")
        try Env.write(root, "Fake.md", "N62LOCK 1 looks locked")
        try Env.write(root, ".trash/Old.md", "# Deleted\n")
        try Env.write(root, ".note62d/x.md", "# Server\n")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: root.appendingPathComponent("Image.png"))
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("Link.md").path, withDestinationPath: "/etc/hosts")
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("LinkDir").path, withDestinationPath: "/etc")
    }
}

struct ACPViewTests {
    @Test(.timeLimit(.minutes(1))) func theAgentSeesOnlyWhatItMay() async throws {
        let env = try await Env.withAgent()
        try env.addHiddenThings()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(excluded: ["Secret"])
                try await link.open()
                let listed = try await link.prompt("list")
                let files = Set(listed.split(separator: ",").map(String.init))
                #expect(files == ["Ostatní.md", "Plán.md", "Work/Notes.md", "Image.png"])
                // Existence, not the wording of an error (it differs between systems). The patterns spare the shell
                // the non-ASCII name, and the visible file proves that the command runs at all.
                let visible = try await link.prompt("has Work/Notes.md")
                let hidden = try await link.prompt("has Priv*/Taj*.md")
                let metadata = try await link.prompt("has .note62/*")
                let server = try await link.prompt("has .note62d")
                let excluded = try await link.prompt("has Secret")
                let locked = try await link.prompt("has Locked.md.n62lock")
                #expect(visible == "present")
                #expect([hidden, metadata, server, excluded, locked] == Array(repeating: "absent", count: 5))
            }
        }
        try await env.sessionsEnded()
    }

    @Test(.timeLimit(.minutes(1))) func theFoldersTheClientExcludesAreLeftOutWhateverTheirSpelling() async throws {
        let env = try await Env.withAgent()
        try Env.write(env.root, "Work/Sub/Deep.md", "# Deep\n")
        try Env.write(env.root, "Work/Keep.md", "# Keep\n")
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(access: "ask", excluded: ["work/sub"])
                try await link.open()
                let files = try await link.prompt("list")
                #expect(files.contains("Work/Keep.md"))
                #expect(!files.contains("Deep"))
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func aVaultThatDoesNotFitIsRefused() async throws {
        let env = try await Env.withAgent { $0.acp.maxSnapshotFiles = 1 }
        try await env.live { port in
            let code = try await connectAgent(port: port) { link in
                try await link.begin(access: "ask")
                try await drain(link)
            }
            #expect(code == 4500)
        }
        try await env.sessionsEnded()
    }

    @Test func theCopiesNobodyHoldsTheLockOfAreRemovedAtStart() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
            "note62d-stale-\(UUID().uuidString)", isDirectory: true)
        defer {
            _ = ACPWorkingCopy.removeTree(folder)
        }
        func session(_ name: String) throws -> URL {
            let url = folder.appendingPathComponent(ACPWorkingCopy.folderPrefix + name)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let dead = try session("aaaaaaaa-1")
        let live = try session("bbbbbbbb-2")
        let fresh = try session("cccccccc-3")
        let other = folder.appendingPathComponent("unrelated")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        // The lock file of a session that is gone: nobody holds the lock. Its tree has what an agent leaves behind.
        FileManager.default.createFile(atPath: dead.appendingPathComponent(ACPWorkingCopy.lockName).path, contents: nil)
        let readOnly = dead.appendingPathComponent("workspace/cache/mod")
        try FileManager.default.createDirectory(at: readOnly, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: readOnly.appendingPathComponent("file"))
        chmod(readOnly.path, 0o555)
        chmod(dead.appendingPathComponent("workspace/cache").path, 0o000)
        // A session that is running holds the lock of its own file.
        let held = live.appendingPathComponent(ACPWorkingCopy.lockName).path
        let descriptor = open(held, O_RDONLY | O_CREAT, 0o600)
        defer { close(descriptor) }
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        let result = ACPWorkingCopy.removeStale(in: folder)
        #expect(result.removed == 1)
        #expect(result.failed == 0)
        #expect(!FileManager.default.fileExists(atPath: dead.path))
        #expect(FileManager.default.fileExists(atPath: live.path))
        // Made a moment ago and without a lock file yet: a session that is being made.
        #expect(FileManager.default.fileExists(atPath: fresh.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}

struct ACPWriteBackTests {
    @Test(.timeLimit(.minutes(1))) func aTokenThatMayOnlyReadNeverWritesAnythingWhateverTheAccess() async throws {
        let env = try await Env.withAgent()
        let before = vaultFiles(env.root)
        try await env.live { port in
            // The right of the token, not a limit of the agent: the access of the client does not change it.
            for access in ["full", "ask"] {
                try await connectAgent(port: port, token: acpReadSecret) { link in
                    try await link.begin(access: access)
                    try await link.open()
                    _ = try await link.prompt("write Plán.md changed")
                    _ = try await link.prompt("write New.md new")
                    _ = try await link.prompt("delete Ostatní.md")
                }
                try await env.sessionsEnded()
            }
        }
        #expect(vaultFiles(env.root) == before)
        #expect(!FileManager.default.fileExists(atPath: env.stateDirectory.appendingPathComponent("audit.log").path))
    }

    @Test(.timeLimit(.minutes(1))) func bothAccessesApplyTheChangesOfAWritingToken() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            for access in ["full", "ask"] {
                try await connectAgent(port: port) { link in
                    try await link.begin(access: access)
                    try await link.open()
                    _ = try await link.prompt("write From-\(access).md written")
                }
                try await env.sessionsEnded()
                #expect(env.text("From-\(access).md") == "written\n")
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func aFolderTheClientDoesNotSendIsNotABoundary() async throws {
        let env = try await Env.withAgent()
        try env.addHiddenThings()
        let secret = env.text("Secret/Plan.md")
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(excluded: ["Secret"])
                try await link.open()
                // Left out of the copy: the agent is not given it...
                #expect(try await link.prompt("has Secret/Plan.md") == "absent")
                // ...but it is not kept out either: a new note there is applied like any other,
                _ = try await link.prompt("write Secret/New.md fresh")
                // and a note the vault already has at that path is a conflict, never an overwrite.
                _ = try await link.prompt("write Secret/Plan.md replaced")
            }
        }
        try await env.sessionsEnded()
        #expect(env.text("Secret/New.md") == "fresh\n")
        #expect(env.text("Secret/Plan.md") == secret)
        #expect(env.auditText().contains(#""outcome":"conflict""#))
    }

    @Test(.timeLimit(.minutes(1))) func theChangesOfAnAgentAreAppliedThroughTheServer() async throws {
        let env = try await Env.withAgent()
        let original = env.text("Plán.md")
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("write New/Deep/Note.md hello world")
                _ = try await link.prompt("write Plán.md replaced text")
                _ = try await link.prompt("delete Ostatní.md")
                // Not notes, and places of the server's own rules: nothing of it reaches the vault.
                _ = try await link.prompt("write notes.txt plain")
                _ = try await link.prompt("write Private/New.md hidden")
                _ = try await link.prompt("link /etc/hosts evil.md")
                // The changes of a turn are in the vault when the turn is over.
                #expect(env.text("New/Deep/Note.md") == "hello world\n")
                #expect(env.text("Plán.md") == "replaced text\n")
                #expect(!env.exists("Ostatní.md"))
                #expect(!env.exists("notes.txt"))
                #expect(!env.exists("Private/New.md"))
                #expect(!env.exists("evil.md"))
                // A second change of the same note replaces it again, and the first text is kept.
                _ = try await link.prompt("write New/Deep/Note.md second")
                #expect(env.text("New/Deep/Note.md") == "second\n")
            }
        }
        try await env.sessionsEnded()
        // The replaced texts are in the version history of the server, the agent's way (restorable).
        let history = try VaultHistory(configuration: env.server.configuration)
        let planVersions = try await history.versions(of: "Plán.md")
        #expect(planVersions.count == 1)
        #expect(planVersions.allSatisfy { $0.reason == .replacedByAgent })
        let noteVersions = try await history.versions(of: "New/Deep/Note.md")
        #expect(noteVersions.count == 1)
        let deleted = try await history.versions(of: "Ostatní.md")
        #expect(deleted.count == 1)
        try await history.restore("Ostatní.md")
        #expect(env.text("Ostatní.md") == "# Ostatní\n\nŽlutoučký kůň skáče.\n")
        try await history.restore("Plán.md")
        #expect(env.text("Plán.md") == original)
        // The audit log names the token and the path and holds no text of a note.
        let audit = env.auditText()
        #expect(audit.contains(#""token":"agent-writer""#))
        #expect(audit.contains(#""tool":"acp_write""#))
        #expect(audit.contains(#""outcome":"refused""#))
        #expect(audit.contains("New/Deep/Note.md"))
        #expect(!audit.contains("hello world"))
        #expect(!audit.contains("replaced text"))
    }

    @Test(.timeLimit(.minutes(1))) func aChangeInTheVaultMeanwhileIsAConflictAndNothingIsOverwritten() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                // Somebody else (a sync client) changes the note after the agent got its copy.
                try Env.write(env.root, "Ostatní.md", "# Somebody else\n")
                try Env.write(env.root, "Plán.md", "# Plán changed by somebody\n")
                _ = try await link.prompt("write Ostatní.md agent version")
                _ = try await link.prompt("delete Plán.md")
                #expect(env.text("Ostatní.md") == "# Somebody else\n")
                #expect(env.text("Plán.md") == "# Plán changed by somebody\n")
                // A note the agent creates where one has appeared meanwhile.
                try Env.write(env.root, "Taken.md", "# Taken\n")
                _ = try await link.prompt("write Taken.md mine")
                #expect(env.text("Taken.md") == "# Taken\n")
            }
        }
        try await env.sessionsEnded()
        // The agent's version is kept beside the note, as the sync client does it; nothing was lost.
        let names = vaultFiles(env.root).keys
        let copy = try #require(names.first { $0.hasPrefix("Ostatní (konflikt fake ") })
        #expect(env.text(copy) == "agent version\n")
        #expect(names.contains { $0.hasPrefix("Taken (konflikt fake ") })
        #expect(env.text("Ostatní.md") == "# Somebody else\n")
        let audit = env.auditText()
        #expect(audit.contains(#""outcome":"conflict""#))
    }

    @Test(.timeLimit(.minutes(1))) func theChangesOfALastTurnAreAppliedWhenTheConnectionEnds() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                // Written by the agent after the turn that the client saw end (a late write of a helper process).
                let path = env.root.deletingLastPathComponent().appendingPathComponent("late.txt").path
                _ = try await link.prompt("pid \(path)")
                _ = try await link.prompt("write Late.md before the end")
            }
        }
        try await env.sessionsEnded()
        #expect(env.text("Late.md") == "before the end\n")
    }

    @Test(.timeLimit(.minutes(1))) func aLockedNoteIsNotWrittenThrough() async throws {
        let env = try await Env.withAgent()
        try Env.write(env.root, "Vault.md.n62lock", "N62LOCK 1 cipher")
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                // A note that would shadow a locked one, and text that looks like the payload of one.
                _ = try await link.prompt("write Vault.md shadow")
                _ = try await link.prompt("write Cipher.md N62LOCK 1 payload")
            }
        }
        try await env.sessionsEnded()
        #expect(!env.exists("Vault.md"))
        #expect(!env.exists("Cipher.md"))
        #expect(env.text("Vault.md.n62lock") == "N62LOCK 1 cipher")
    }
}

private extension Env {
    var stateDirectory: URL { base.appendingPathComponent("index-state", isDirectory: true) }

    func auditText() -> String {
        (try? String(contentsOf: stateDirectory.appendingPathComponent("audit.log"), encoding: .utf8)) ?? ""
    }
}

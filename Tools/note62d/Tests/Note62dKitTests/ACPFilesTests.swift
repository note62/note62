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

    /// Waits until every session has ended and the working copies are gone.
    func sessionsEnded() async throws {
        try await eventually(seconds: 20, "the sessions did not end") {
            server.agents.activeSessions == 0 && workingCopies.isEmpty
        }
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
                try await link.begin(permission: "write", excluded: ["Secret"])
                try await link.open()
                let listed = try await link.prompt("list")
                let files = Set(listed.split(separator: ",").map(String.init))
                #expect(files == ["Ostatní.md", "Plán.md", "Work/Notes.md", "Image.png"])
                let hidden = try await link.prompt("cat Private/Tajné.md")
                #expect(hidden.contains("No such file"))
                let metadata = try await link.prompt("cat .note62/vault.json")
                #expect(metadata.contains("No such file"))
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
                try await link.begin(permission: "read", excluded: ["work/sub"])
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
                try await link.begin(permission: "read")
                try await drain(link)
            }
            #expect(code == 4500)
        }
        try await env.sessionsEnded()
    }

    @Test func theCopyIsRemovedAndStaleCopiesOfDeadProcessesToo() throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
            "note62d-stale-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stale = folder.appendingPathComponent("\(ACPWorkingCopy.folderPrefix)99999999-\(UUID().uuidString)")
        let own = folder.appendingPathComponent("\(ACPWorkingCopy.folderPrefix)\(getpid())-\(UUID().uuidString)")
        let other = folder.appendingPathComponent("unrelated")
        for url in [stale, own, other] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        ACPWorkingCopy.removeStale(in: folder)
        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(FileManager.default.fileExists(atPath: own.path))
        #expect(FileManager.default.fileExists(atPath: other.path))
    }
}

struct ACPWriteBackTests {
    @Test(.timeLimit(.minutes(1))) func readLevelNeverWritesAnything() async throws {
        let env = try await Env.withAgent()
        let before = vaultFiles(env.root)
        try await env.live { port in
            // `read`, `drafts` (the same here) and `write` asked by a token that may only read.
            for (token, level) in [(acpWriteSecret, "read"), (acpWriteSecret, "drafts"), (acpReadSecret, "write")] {
                try await connectAgent(port: port, token: token) { link in
                    try await link.begin(permission: level)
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

    @Test(.timeLimit(.minutes(1))) func writeLevelAppliesTheChangesThroughTheServer() async throws {
        let env = try await Env.withAgent()
        let original = env.text("Plán.md")
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin(permission: "write", excluded: ["Secret"])
                try await link.open()
                _ = try await link.prompt("write New/Deep/Note.md hello world")
                _ = try await link.prompt("write Plán.md replaced text")
                _ = try await link.prompt("delete Ostatní.md")
                // Not notes, and places the agent may not write to: nothing of it reaches the vault.
                _ = try await link.prompt("write notes.txt plain")
                _ = try await link.prompt("write Secret/New.md hidden")
                _ = try await link.prompt("write Private/New.md hidden")
                _ = try await link.prompt("link /etc/hosts evil.md")
                // The changes of a turn are in the vault when the turn is over.
                #expect(env.text("New/Deep/Note.md") == "hello world\n")
                #expect(env.text("Plán.md") == "replaced text\n")
                #expect(!env.exists("Ostatní.md"))
                #expect(!env.exists("notes.txt"))
                #expect(!env.exists("Secret/New.md"))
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
                try await link.begin(permission: "write")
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
                try await link.begin(permission: "write")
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
                try await link.begin(permission: "write")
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

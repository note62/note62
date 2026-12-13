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

    var audit: String {
        let url = base.appendingPathComponent("index-state").appendingPathComponent("audit.log")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func count(in folder: String) -> Int {
        let url = root.appendingPathComponent(folder)
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).count
    }
}

struct ACPWriteBackSafetyTests {
    @Test(.timeLimit(.minutes(1))) func nonNotesDoNotUseUpTheLimitAndTheRestIsAppliedAtTheEnd() async throws {
        let env = try await Env.withAgent { $0.acp.maxChangesPerSync = 2 }
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                // A tree of tools (a lot of files that are no notes), then five notes in one turn.
                _ = try await link.prompt("many .git/object 40")
                _ = try await link.prompt("many Batch/n 5 .md")
                // Two of the five are applied at the end of the turn, the others wait for the next look.
                #expect(env.count(in: "Batch") == 2)
                _ = try await link.prompt("list")
                #expect(env.count(in: "Batch") == 4)
            }
        }
        try await env.sessionsEnded()
        // The end of the session applies what is left, whatever the limit.
        #expect(env.count(in: "Batch") == 5)
        #expect(!env.exists(".git"))
    }

    @Test(.timeLimit(.minutes(1))) func aFolderThatCannotBeReadIsNotADeletion() async throws {
        let env = try await Env.withAgent()
        try Env.write(env.root, "Dir/A.md", "# A\n")
        try Env.write(env.root, "Dir/B.md", "# B\n")
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("chmod 000 Dir")
                _ = try await link.prompt("write New.md written after")
            }
        }
        try await env.sessionsEnded()
        #expect(env.exists("Dir/A.md"))
        #expect(env.exists("Dir/B.md"))
        // Nothing was applied while the copy could not be read (a user that may read everything sees no error).
        if getuid() != 0 {
            #expect(!env.exists("New.md"))
            #expect(env.audit.contains("could not be read"))
        }
    }

    @Test(.timeLimit(.minutes(1))) func aFolderTheAgentReplacedByALinkIsNeitherDeletedNorFollowed() async throws {
        let env = try await Env.withAgent()
        try Env.write(env.root, "Dir/A.md", "# A\n")
        let secret = env.root.appendingPathComponent("Private").path
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("swapdir Dir \(secret)")
                _ = try await link.prompt("write Other.md after")
            }
        }
        try await env.sessionsEnded()
        #expect(env.text("Dir/A.md") == "# A\n")
        #expect(!env.exists("Dir/Tajné.md"))
        #expect(env.exists("Private/Tajné.md"))
        #expect(env.audit.contains("not a deletion"))
        #expect(env.text("Other.md") == "after\n")
    }

    @Test(.timeLimit(.minutes(1))) func aHardLinkAndAPipeInTheCopyAreNotApplied() async throws {
        let env = try await Env.withAgent()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("hardlink Plán.md Copy.md")
                _ = try await link.prompt("mkfifo Pipe.md")
                _ = try await link.prompt("write Fine.md fine")
            }
        }
        try await env.sessionsEnded()
        #expect(!env.exists("Copy.md"))
        #expect(!env.exists("Pipe.md"))
        #expect(env.text("Fine.md") == "fine\n")
    }

    @Test(.timeLimit(.minutes(1))) func moreDeletionsThanTheLimitLeaveTheRestInTheVault() async throws {
        let env = try await Env.withAgent { $0.acp.maxDeletesPerSync = 2 }
        for number in 0..<6 { try Env.write(env.root, "Many/n\(number).md", "# \(number)\n") }
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("rmrf Many")
                #expect(env.count(in: "Many") == 4)
            }
        }
        try await env.sessionsEnded()
        // Two at the end of the turn, two more at the end of the session; the last two stay and are said in the audit.
        #expect(env.count(in: "Many") == 2)
        #expect(env.audit.contains("2 deletions not applied"))
    }

    @Test(.timeLimit(.minutes(1))) func aRevokedTokenDoesNotApplyWhatTheAgentDidMeanwhile() async throws {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
            "tokens-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = folder.appendingPathComponent("tokens.json")
        var hooks = NoteServer.Hooks()
        hooks.registryInterval = 0.05
        hooks.acpRecheck = .milliseconds(100)
        let env = try await Env.withAgent(adjust: { $0.tokenStore = store.path }, hooks: hooks)
        let secret = try TokenCommands.add(
            NewToken(name: "revocable", permission: "write", scopes: ["acp"]), store: TokenStore(path: store.path),
            configuration: env.server.configuration)
        let trigger = folder.appendingPathComponent("go")
        let done = folder.appendingPathComponent("done")
        try await env.live { port in
            let code = try await connectAgent(port: port, token: secret) { link in
                try await link.begin()
                try await link.open()
                // The agent writes a note after the turn, when the token is still valid but nothing was applied yet.
                _ = try await link.prompt("late Late.md \(done.path) \(trigger.path)")
                FileManager.default.createFile(atPath: trigger.path, contents: nil)
                try await eventually(seconds: 20, "the agent did not write") {
                    FileManager.default.fileExists(atPath: done.path)
                }
                try TokenCommands.revoke(name: "revocable", store: TokenStore(path: store.path))
                try await drain(link)
            }
            #expect(code == 4401)
        }
        try await env.sessionsEnded()
        #expect(!env.exists("Late.md"))
    }
}

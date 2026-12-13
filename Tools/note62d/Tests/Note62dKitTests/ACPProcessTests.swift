import Foundation
import Testing

@testable import Note62dKit

/// Whether a process no longer exists (a zombie still exists, so this also proves it was waited for).
private func isGone(_ pid: Int32) -> Bool {
    kill(pid, 0) != 0 && errno == ESRCH
}

private func readPID(_ url: URL) throws -> Int32 {
    let text = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let pid = Int32(text) else { throw TestFailure("no pid in \(url.lastPathComponent)") }
    return pid
}

private func pidFile() -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("note62d-pid-\(UUID().uuidString)")
}

struct ACPProcessTests {
    @Test(.timeLimit(.minutes(1))) func theAgentAndItsChildrenAreGoneWhenTheConnectionEnds() async throws {
        let env = try await Env.withAgent()
        let agentFile = pidFile()
        let childFile = pidFile()
        defer { for url in [agentFile, childFile] { try? FileManager.default.removeItem(at: url) } }
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("pid \(agentFile.path)")
                _ = try await link.prompt("spawn \(childFile.path)")
                let agent = try readPID(agentFile)
                let child = try readPID(childFile)
                #expect(!isGone(agent))
                #expect(!isGone(child))
            }
        }
        let agent = try readPID(agentFile)
        let child = try readPID(childFile)
        try await eventually(seconds: 20, "the processes were not ended") { isGone(agent) && isGone(child) }
        try await env.sessionsEnded()
    }

    @Test(.timeLimit(.minutes(1))) func anAgentThatIgnoresTerminateIsKilledAfterTheGracePeriod() async throws {
        let env = try await Env.withAgent(mode: "ignore-term")
        let agentFile = pidFile()
        defer { try? FileManager.default.removeItem(at: agentFile) }
        let started = Date()
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("pid \(agentFile.path)")
            }
        }
        let agent = try readPID(agentFile)
        try await eventually(seconds: 20, "the stubborn agent was not killed") { isGone(agent) }
        #expect(Date().timeIntervalSince(started) < 15)
        try await env.sessionsEnded()
    }

    @Test(.timeLimit(.minutes(1))) func theAgentsAreEndedWhenTheServerStops() async throws {
        let env = try await Env.withAgent()
        let agentFile = pidFile()
        defer { try? FileManager.default.removeItem(at: agentFile) }
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("pid \(agentFile.path)")
                _ = try await link.prompt("write Shutdown.md kept")
                // The client keeps reading, as it does while the server stops, so that it sees the close.
                async let stopping: Void = env.server.stopAgents()
                try await drain(link)
                await stopping
                let agent = try readPID(agentFile)
                #expect(isGone(agent))
                #expect(env.workingCopies.isEmpty)
            }
        }
        // What the agent wrote before the end of the server is applied (the last turn is not lost).
        #expect((try? String(contentsOf: env.root.appendingPathComponent("Shutdown.md"), encoding: .utf8)) == "kept\n")
    }

    @Test(.timeLimit(.minutes(1))) func theAgentGetsOnlyTheEnvironmentTheConfigurationGivesIt() async throws {
        setenv("NOTE62D_SECRET_FOR_TEST", "must-not-leak", 1)
        setenv("ACP_TEST_PASSED", "yes", 1)
        setenv("ACP_TEST_WITHHELD", "no", 1)
        defer {
            unsetenv("NOTE62D_SECRET_FOR_TEST")
            unsetenv("ACP_TEST_PASSED")
            unsetenv("ACP_TEST_WITHHELD")
        }
        let env = try await Env.withAgent { configuration in
            configuration.acp.agents[0].passEnvironment = ["ACP_TEST_PASSED", "NOTE62D_SECRET_FOR_TEST"]
            configuration.acp.agents[0].environment = ["ACP_TEST_FIXED": "{cwd}"]
        }
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                let names = try await link.prompt("env")
                #expect(names.contains("ACP_TEST_PASSED"))
                #expect(names.contains("ACP_TEST_FIXED"))
                #expect(names.contains("TMPDIR"))
                #expect(!names.contains("ACP_TEST_WITHHELD"))
                #expect(!names.contains("NOTE62D"))
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func theDiagnosticsOfTheAgentReachTheLogWithoutTokensOrNotes() async throws {
        let lines = LineBox()
        let env = try await Env.withAgent(log: { lines.add($0) })
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("write Logged.md secret words of a note")
            }
        }
        try await env.sessionsEnded()
        let text = lines.lines.joined(separator: "\n")
        #expect(text.contains("diagnostics of the agent"))
        #expect(!text.contains(acpWriteSecret))
        #expect(!text.contains("secret words of a note"))
        #expect(!text.contains("Plán"))
    }
}

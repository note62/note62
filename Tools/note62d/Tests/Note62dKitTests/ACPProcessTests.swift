import Foundation
import Testing

@testable import Note62dKit

/// Whether a process no longer exists (a zombie still exists, so this also proves it was waited for).
private func isGone(_ pid: Int32) -> Bool {
    kill(pid, 0) != 0 && errno == ESRCH
}

/// The state letter of a process (`R`, `S`, `Z` for a zombie…), or nil when it does not exist. On Linux it comes from
/// `/proc`; elsewhere only existence is known.
private func processState(_ pid: Int32) -> String? {
    #if os(Linux)
    guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
        let close = stat.lastIndex(of: ")")
    else { return nil }
    return stat[stat.index(after: close)...].split(separator: " ").first.map(String.init)
    #else
    return isGone(pid) ? nil : "?"
    #endif
}

/// Whether a helper process of the agent no longer runs. A zombie does not run: when its parent is gone, a container
/// without an init that waits for orphans leaves it in the table for good, which the server cannot change. A process
/// that is still running (or sleeping) does count.
private func hasEnded(_ pid: Int32) -> Bool {
    guard let state = processState(pid) else { return true }
    return state == "Z" || state == "X"
}

private func describe(_ pids: [String: Int32]) -> String {
    pids.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value): \(processState($0.value) ?? "gone")" }
        .joined(separator: ", ")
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
                #expect(!hasEnded(child))
            }
        }
        let agent = try readPID(agentFile)
        let child = try readPID(childFile)
        // The agent is our own child and must be waited for; its helper may be a zombie that nobody collects.
        try await eventually(
            seconds: 20, "the processes were not ended (\(describe(["agent": agent, "child": child])))"
        ) { isGone(agent) && hasEnded(child) }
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
        let kept = try String(contentsOf: env.root.appendingPathComponent("Shutdown.md"), encoding: .utf8)
        #expect(kept == "kept\n")
    }

    @Test(.timeLimit(.minutes(1))) func theAgentGetsOnlyTheEnvironmentTheConfigurationGivesIt() async throws {
        // The environment of the server is a parameter, so the test changes nothing in its own process.
        var hooks = NoteServer.Hooks()
        hooks.environment = [
            "PATH": "/usr/bin:/bin", "NOTE62D_SECRET_FOR_TEST": "must-not-leak", "ACP_TEST_PASSED": "yes",
            "ACP_TEST_WITHHELD": "no",
        ]
        let env = try await Env.withAgent(
            adjust: { configuration in
                configuration.acp.agents[0].passEnvironment = ["ACP_TEST_PASSED"]
                configuration.acp.agents[0].environment = ["ACP_TEST_FIXED": "{cwd}"]
            }, hooks: hooks)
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

    @Test func noVariableOfTheServerWithTheSecretsIsEverPassedOn() {
        var agent = ACPAgentConfiguration(name: "a", command: "agent")
        agent.passEnvironment = ["NOTE62D_TOKENS", "API_KEY"]
        let server = ["NOTE62D_TOKENS": "secret", "API_KEY": "key", "HOME": "/home/x", "OTHER": "no"]
        let result = ACPEnvironment.build(for: agent, server: server, temporary: "/t", workingDirectory: "/w")
        #expect(result["NOTE62D_TOKENS"] == nil)
        #expect(result["API_KEY"] == "key")
        #expect(result["HOME"] == "/home/x")
        #expect(result["OTHER"] == nil)
    }

    @Test(.timeLimit(.minutes(1))) func theAgentInheritsNoDescriptorOfTheServer() async throws {
        let env = try await Env.withAgent()
        // A descriptor that is not close-on-exec, as a file being written in the vault was on Linux.
        let leaked = open("/dev/null", O_RDONLY)
        defer { close(leaked) }
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                let open = try await link.prompt("fds")
                let numbers = open.split(separator: ",").compactMap { Int32($0) }
                #expect(!numbers.contains(leaked))
                // At most the descriptor of the script itself (some shells keep one), nothing of the server.
                #expect(numbers.count <= 1)
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func aLongLineOnTheErrorStreamIsCutAndTheAgentGoesOn() async throws {
        let lines = LineBox()
        let env = try await Env.withAgent(log: { lines.add($0) })
        try await env.live { port in
            try await connectAgent(port: port) { link in
                try await link.begin()
                try await link.open()
                _ = try await link.prompt("stderr \(ACPConfiguration.maxMessageBytes + 1000)")
                let answer = try await link.prompt("list")
                #expect(answer.contains("Plán.md"))
            }
        }
        try await env.sessionsEnded()
        let long = lines.lines.filter { $0.contains("eeee") }
        #expect(long.count == 1)
        #expect(long.allSatisfy { $0.count < 3000 })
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

/// Counts the descriptors a start of an agent makes and closes.
private final class Descriptors: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var opened: [Int32] = []
    private(set) var closed: [Int32] = []
    var pipes = 0
    func plumbing(failingAt failing: Int?) -> AgentProcess.Plumbing {
        var plumbing = AgentProcess.Plumbing()
        let real = plumbing
        plumbing.makePipe = { [self] in
            let number = lock.withLock { () -> Int in
                pipes += 1
                return pipes
            }
            if number == failing { throw AgentProcess.Failure.spawn(24) }
            let ends = try real.makePipe()
            lock.withLock { opened += [ends.read, ends.write] }
            return ends
        }
        plumbing.close = { [self] descriptor in
            lock.withLock { closed += [descriptor] }
            real.close(descriptor)
        }
        return plumbing
    }
}

struct AgentDescriptorTests {
    @Test(arguments: [1, 2, 3]) func aPipeThatCannotBeMadeLeavesNoDescriptorOpen(failing: Int) {
        let counter = Descriptors()
        var failed = false
        do {
            _ = try AgentProcess(
                command: "/bin/true", arguments: [], workingDirectory: "/", environment: [:], maxLineBytes: 1000,
                plumbing: counter.plumbing(failingAt: failing), onError: { _ in })
        } catch {
            failed = true
        }
        #expect(failed)
        #expect(counter.opened.count == (failing - 1) * 2)
        #expect(Set(counter.closed) == Set(counter.opened) && counter.closed.count == counter.opened.count)
    }
}

private final class Watched: @unchecked Sendable {
    private let lock = NSLock()
    private var objects: [() -> AnyObject?] = []
    func watch(_ object: AnyObject) {
        lock.withLock { objects.append({ [weak object] in object }) }
    }
    var alive: Int { lock.withLock { objects.filter { $0() != nil }.count } }
    var count: Int { lock.withLock { objects.count } }
}

struct ACPSessionMemoryTests {
    @Test(.timeLimit(.minutes(1))) func theResourcesOfAnEndedSessionAreReleased() async throws {
        let watched = Watched()
        var hooks = NoteServer.Hooks()
        hooks.acpObserveResources = { watched.watch($0) }
        let env = try await Env.withAgent(hooks: hooks)
        try await env.live { port in
            for _ in 0..<2 {
                try await connectAgent(port: port) { link in
                    try await link.begin(permission: "write")
                    try await link.open()
                    _ = try await link.prompt("write Memory.md kept")
                }
            }
        }
        try await env.sessionsEnded()
        #expect(watched.count == 2)
        try await eventually(seconds: 20, "the resources of a session are still held") { watched.alive == 0 }
    }
}

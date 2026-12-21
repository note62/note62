import Foundation
import Testing

@testable import AgentKit

@Suite("Agent command and PATH")
struct ACPLaunchTests {
    @Test func extractsThePathFromNoisyShellOutput() {
        let marker = LoginShellPath.marker
        #expect(
            LoginShellPath.extract(from: "Welcome!\nLast login: today\n\(marker)/opt/homebrew/bin:/usr/bin\(marker)\n")
                == "/opt/homebrew/bin:/usr/bin")
        #expect(LoginShellPath.extract(from: "\(marker)/a:/b\(marker)") == "/a:/b")
        #expect(LoginShellPath.extract(from: "no marker at all") == nil)
        #expect(LoginShellPath.extract(from: "\(marker)/only/opened") == nil)
        #expect(LoginShellPath.extract(from: "\(marker)\(marker)") == nil)
        #expect(LoginShellPath.extract(from: "\(marker)/a\n/b\(marker)") == nil)
    }

    @Test func findsTheFirstExecutableInTheSearchPath() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("acp-path-\(UUID().uuidString)", isDirectory: true)
        let first = base.appendingPathComponent("first", isDirectory: true)
        let second = base.appendingPathComponent("second", isDirectory: true)
        try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        // Not executable in the first directory, executable in the second; a folder with the name is no command.
        try Data("#!/bin/sh\n".utf8).write(to: first.appendingPathComponent("agent"))
        try Data("#!/bin/sh\n".utf8).write(to: second.appendingPathComponent("agent"))
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: second.appendingPathComponent("agent").path)
        try FileManager.default.createDirectory(
            at: first.appendingPathComponent("folder"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: second.appendingPathComponent("folder"), withIntermediateDirectories: true)

        let searchPath = "\(first.path)::\(second.path)"
        #expect(
            LoginShellPath.resolve("agent", searchPath: searchPath)?.path == second.appendingPathComponent("agent").path
        )
        #expect(LoginShellPath.resolve("folder", searchPath: searchPath) == nil)
        #expect(LoginShellPath.resolve("missing", searchPath: searchPath) == nil)
        #expect(
            LoginShellPath.resolve(second.appendingPathComponent("agent").path, searchPath: "")?.lastPathComponent
                == "agent")
        #expect(LoginShellPath.resolve(first.appendingPathComponent("agent").path, searchPath: searchPath) == nil)
    }

    @Test func relativeCommandsAndSearchDirectoriesAreNotResolved() throws {
        #expect(LoginShellPath.resolve("./sh", searchPath: "/bin") == nil)
        #expect(LoginShellPath.resolve("bin/sh", searchPath: "/") == nil)
        #expect(LoginShellPath.resolve("sh", searchPath: "bin:.:/bin")?.path == "/bin/sh")
        #expect(LoginShellPath.resolve("sh", searchPath: "bin:.") == nil)
    }

    @Test func theEnvironmentOfAnAgentHasNoSecretsOfTheApplication() {
        let base = [
            "PATH": "/old", "HOME": "/home/u", "LANG": "en_US.UTF-8", "GITHUB_TOKEN": "a", "AWS_ACCESS_KEY_ID": "b",
            "ANTHROPIC_API_KEY": "c", "MY_SERVICE_SECRET": "d", "DB_PASSWORD": "e", "STRIPE_KEY": "f",
            "NODE_OPTIONS": "--x",
        ]
        let command = ACPAgentCommand(
            id: "a", name: "a", executable: "a", environment: ["ANTHROPIC_API_KEY": "own", "EXTRA": "1"])
        let environment = ACPAgentEnvironment.make(base: base, path: "/new", command: command)
        #expect(
            environment == [
                "PATH": "/new", "HOME": "/home/u", "LANG": "en_US.UTF-8", "NODE_OPTIONS": "--x",
                "ANTHROPIC_API_KEY": "own", "EXTRA": "1",
            ])
    }

    @Test func presetsAreEditableConfiguration() throws {
        let presets = ACPAgentCommand.presets
        #expect(Set(presets.map(\.id)).count == presets.count)
        #expect(!presets.contains { $0.id == "gemini" })
        #expect(presets.contains { $0.id == "antigravity" && $0.executable == "agy" && $0.arguments == ["acp"] })
        var custom = try #require(presets.first)
        custom.arguments = ["--verbose"]
        custom.environment = ["KEY": "value"]
        let data = try JSONEncoder().encode(custom)
        #expect(try JSONDecoder().decode(ACPAgentCommand.self, from: data) == custom)
    }
}

#if os(macOS)
@Suite("Agent process (macOS)")
struct ACPProcessTests {
    private func workingDirectory() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
    }

    @Test func startsACommandAndTalksToItOverStdio() async throws {
        // `cat` stands for an agent: it sends back every line it gets.
        let command = ACPAgentCommand(id: "cat", name: "cat", executable: "cat")
        let process = try await ACPAgentProcess.launch(
            command, workingDirectory: workingDirectory(), searchPath: "/bin:/usr/bin")
        var incoming = process.transport.messages.makeAsyncIterator()
        try await process.transport.send(Data(#"{"jsonrpc":"2.0","method":"ping"}"#.utf8))
        let line = try await incoming.next()
        #expect(line.map { utf8($0) } == #"{"jsonrpc":"2.0","method":"ping"}"#)
        #expect(process.isRunning)

        await process.terminate()
        #expect(!process.isRunning)
        #expect(process.terminationStatus != nil)
        // The stream of messages ended with the process.
        #expect(try await incoming.next() == nil)
    }

    @Test func aMissingCommandIsALaunchError() async throws {
        let command = ACPAgentCommand(id: "x", name: "x", executable: "note62-no-such-agent")
        await #expect(throws: ACPError.launchFailed("The command 'note62-no-such-agent' was not found.")) {
            try await ACPAgentProcess.launch(
                command, workingDirectory: workingDirectory(), searchPath: "/bin:/usr/bin")
        }
    }

    @Test func anAgentThatExitsEndsTheConnection() async throws {
        let command = ACPAgentCommand(
            id: "sh", name: "sh", executable: "sh", arguments: ["-c", "echo boom >&2; exit 3"])
        let process = try await ACPAgentProcess.launch(
            command, workingDirectory: workingDirectory(), searchPath: "/bin:/usr/bin")
        var incoming = process.transport.messages.makeAsyncIterator()
        #expect(try await incoming.next() == nil)
        await eventually("exit status") { process.terminationStatus == 3 }
        await eventually("standard error") { process.errorOutputTail.contains("boom") }
        await process.terminate()
    }

    @Test func theEnvironmentOfTheCommandIsPassedOn() async throws {
        let command = ACPAgentCommand(
            id: "sh", name: "sh", executable: "sh",
            arguments: ["-c", #"printf '{"v":"%s","p":"%s"}\n' "$N62_TEST" "$(pwd -P)""#],
            environment: ["N62_TEST": "hello"])
        let directory = workingDirectory().appendingPathComponent("acp-cwd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let process = try await ACPAgentProcess.launch(
            command, workingDirectory: directory, searchPath: "/bin:/usr/bin")
        var incoming = process.transport.messages.makeAsyncIterator()
        let line = try #require(try await incoming.next())
        let value = try #require(JSONValue.parse(line))
        #expect(value["v"]?.stringValue == "hello")
        #expect(value["p"]?.stringValue?.hasSuffix(directory.lastPathComponent) == true)
        await process.terminate()
    }

    @Test func aSandboxedApplicationDoesNotStartAgents() async throws {
        let command = ACPAgentCommand(id: "cat", name: "cat", executable: "cat")
        await #expect(throws: ACPError.self) {
            try await ACPAgentProcess.launch(
                command, workingDirectory: workingDirectory(), searchPath: "/bin:/usr/bin",
                applicationEnvironment: ["APP_SANDBOX_CONTAINER_ID": "cz.example"])
        }
    }

    @Test func theDirectBuildStartsAgentsEvenWithTheSandboxVariable() async throws {
        let command = ACPAgentCommand(id: "cat", name: "cat", executable: "cat")
        let process = try await ACPAgentProcess.launch(
            command, workingDirectory: workingDirectory(), searchPath: "/bin:/usr/bin",
            applicationEnvironment: ["APP_SANDBOX_CONTAINER_ID": "cz.example"], isDirectBuild: true)
        await process.terminate()
    }

    @Test func terminatingKillsAnAgentThatIgnoresSIGTERMAndDoesNotReadItsInput() async throws {
        // Ignores SIGTERM (inherited by `sleep`) and never reads stdin, so a large message blocks the writer.
        let command = ACPAgentCommand(
            id: "sh", name: "sh", executable: "sh", arguments: ["-c", "trap '' TERM; exec sleep 60"])
        let process = try await ACPAgentProcess.launch(
            command, workingDirectory: workingDirectory(), searchPath: "/bin:/usr/bin")
        Task { try? await process.transport.send(Data(repeating: 0x61, count: 1_048_576)) }
        try await Task.sleep(for: .milliseconds(200))

        let done = Flag()
        Task {
            await process.terminate(grace: .milliseconds(300))
            done.set()
        }
        await eventually(timeout: .seconds(5), "terminate returns") { done.isSet }
        #expect(!process.isRunning)
    }

    @Test func aLoginShellThatHangsIsKilledAfterTheTimeout() async throws {
        let directory = workingDirectory().appendingPathComponent("acp-shell-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shell = directory.appendingPathComponent("shell")
        try Data("#!/bin/sh\ntrap '' TERM\nexec sleep 60\n".utf8).write(to: shell)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)

        let finished = Flag()
        Task {
            let path = await LoginShellPath.read(shell: shell.path, timeout: 0.3)
            #expect(path == nil)
            finished.set()
        }
        await eventually(timeout: .seconds(8), "the read gives up") { finished.isSet }
    }

    /// Runs a login shell whose startup leaves a process behind that keeps standard output open until the test lets
    /// it go (at the latest after two minutes), then does `then`. Gives what the read found, or `.stillReading` when
    /// it had not finished a minute later: a read that waited for the end of the pipe never finishes while the
    /// process holds it, however slow the machine is, and a correct one finishes as soon as the shell exits.
    private func readWithAPipeHolder(then: String) async throws -> PipeHolderRead {
        let directory = workingDirectory().appendingPathComponent("acp-shell-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Removing the folder lets the holder go too.
        defer { try? FileManager.default.removeItem(at: directory) }
        let release = directory.appendingPathComponent("release")
        let shell = directory.appendingPathComponent("shell")
        let holder =
            "i=0; while [ -d '\(directory.path)' ] && [ ! -e '\(release.path)' ] && [ $i -lt 1200 ]; "
            + "do sleep 0.1; i=$((i+1)); done"
        try Data("#!/bin/sh\n(\(holder)) &\n\(then)\n".utf8).write(to: shell)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)

        let done = Flag()
        let reading = Task {
            let path = await LoginShellPath.read(shell: shell.path, timeout: 300)
            done.set()
            return path
        }
        await eventually(timeout: .seconds(60), "the read finishes while the pipe is held") { done.isSet }
        guard done.isSet else {
            // Let the holder go, so the read (and the test) ends.
            FileManager.default.createFile(atPath: release.path, contents: nil)
            _ = await reading.value
            return .stillReading
        }
        return .finished(await reading.value)
    }

    private enum PipeHolderRead: Equatable {
        case finished(String?)
        case stillReading
    }

    @Test func aBackgroundProcessHoldingThePipeDoesNotDelayTheAnswer() async throws {
        let answer = "printf '\(LoginShellPath.marker)/first:/second\(LoginShellPath.marker)'"
        #expect(try await readWithAPipeHolder(then: answer) == .finished("/first:/second"))
    }

    @Test func aShellThatExitsLeavingThePipeOpenWithoutAnAnswerFailsAtOnce() async throws {
        #expect(try await readWithAPipeHolder(then: "exit 0") == .finished(nil))
    }

    @Test func theLoginShellAnswersWithAPath() async throws {
        let path = await LoginShellPath.read(shell: "/bin/sh", timeout: 10)
        #expect(path?.contains("/usr/bin") == true)
    }
}
#endif

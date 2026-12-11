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

    @Test func presetsAreEditableConfiguration() throws {
        let presets = ACPAgentCommand.presets
        #expect(Set(presets.map(\.id)).count == presets.count)
        #expect(presets.contains { $0.id == "gemini" && $0.arguments == ["--experimental-acp"] })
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

    @Test func theLoginShellAnswersWithAPath() async throws {
        let path = await LoginShellPath.read(shell: "/bin/sh", timeout: 10)
        #expect(path?.contains("/usr/bin") == true)
    }
}
#endif

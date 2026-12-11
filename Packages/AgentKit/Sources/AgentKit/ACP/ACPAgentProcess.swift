import Foundation

/// How to start a CLI agent: configuration, not code. The application keeps a list of these in its settings
/// (docs/08, "Spuštění"). `executable` is a name looked up in the PATH of the user's login shell, or an absolute path.
public struct ACPAgentCommand: Sendable, Equatable, Hashable, Codable, Identifiable {
    public var id: String
    /// The name in the agent picker.
    public var name: String
    public var executable: String
    public var arguments: [String]
    /// Added to the environment of the agent.
    public var environment: [String: String]

    public init(
        id: String, name: String, executable: String, arguments: [String] = [], environment: [String: String] = [:]
    ) {
        self.id = id
        self.name = name
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }

    /// The presets of docs/08. The commands are **not verified** against the current releases of the agents (the
    /// packages and flags change fast), so the user can edit them and the application must not rely on them.
    public static let presets: [ACPAgentCommand] = [
        ACPAgentCommand(id: "claude-code", name: "Claude Code", executable: "claude-code-acp"),
        ACPAgentCommand(id: "codex", name: "Codex", executable: "codex-acp"),
        ACPAgentCommand(id: "gemini", name: "Gemini CLI", executable: "gemini", arguments: ["--experimental-acp"]),
        ACPAgentCommand(id: "copilot", name: "GitHub Copilot CLI", executable: "copilot", arguments: ["--acp"]),
    ]
}

/// The PATH of the user's login shell. An application started from the Finder has a short PATH without Homebrew and
/// npm, so the binaries of agents are not found in it.
public enum LoginShellPath {
    static let marker = "__NOTE62_PATH__"

    /// Takes the PATH out of the output of `printf '__NOTE62_PATH__%s__NOTE62_PATH__' "$PATH"`; anything the shell
    /// printed around it (a greeting, warnings of the profile) is ignored.
    static func extract(from output: String) -> String? {
        guard let start = output.range(of: marker, options: .backwards) else { return nil }
        // The last marker closes the value, the one before opens it.
        let head = output[..<start.lowerBound]
        guard let open = head.range(of: marker, options: .backwards) else { return nil }
        let path = String(output[open.upperBound..<start.lowerBound])
        return path.isEmpty || path.contains("\n") ? nil : path
    }

    /// The first executable file called `name` in the directories of `searchPath` (colon separated). A name with a
    /// slash is taken as it is when it is executable.
    public static func resolve(_ name: String, searchPath: String) -> URL? {
        let manager = FileManager.default
        if name.contains("/") {
            return manager.isExecutableFile(atPath: name) ? URL(fileURLWithPath: name) : nil
        }
        for directory in searchPath.split(separator: ":") where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            let isFile = manager.fileExists(atPath: candidate.path, isDirectory: &isDirectory) && !isDirectory.boolValue
            if isFile && manager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// Directories where Homebrew and the common installers put binaries; the fallback when the shell cannot be
    /// asked.
    static let fallbackDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
}

#if os(macOS)
extension LoginShellPath {
    /// Asks the login shell of the user for its PATH (`$SHELL -l -i -c …`, so both the profile and the rc file
    /// are read). Returns `nil` when the shell fails or does not answer within `timeout` seconds.
    public static func read(shell: String? = nil, timeout: TimeInterval = 5) async -> String? {
        let shellPath = shell ?? ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: shellPath)
                process.arguments = ["-l", "-i", "-c", "printf '\(marker)%s\(marker)' \"$PATH\""]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                do { try process.run() } catch {
                    continuation.resume(returning: nil)
                    return
                }
                let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                watchdog.cancel()
                guard process.terminationStatus == 0, let text = String(bytes: data, encoding: .utf8) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: extract(from: text))
            }
        }
    }
}

/// A running agent process and the transport to its standard input and output. The agent is started only on
/// macOS (docs/08): the Mac App Store sandbox forbids it, iOS has no processes, and Linux talks to agents through
/// `note62-bridge`.
public final class ACPAgentProcess: @unchecked Sendable {
    public let transport: PipeTransport
    public let command: ACPAgentCommand
    private let process: Process
    private let lock = NSLock()
    private var errorOutput: [UInt8] = []
    private static let maxErrorBytes = 16 * 1024

    private init(command: ACPAgentCommand, process: Process, transport: PipeTransport) {
        self.command = command
        self.process = process
        self.transport = transport
    }

    /// Starts the agent in `workingDirectory` (the vault root).
    /// - Parameter searchPath: where to look for the executable and what to put in its PATH; by default the PATH
    ///   of the login shell.
    public static func launch(
        _ command: ACPAgentCommand, workingDirectory: URL, searchPath: String? = nil
    ) async throws -> ACPAgentProcess {
        var path = searchPath
        if path == nil { path = await LoginShellPath.read() }
        let resolvedPath =
            path
            ?? ([ProcessInfo.processInfo.environment["PATH"]].compactMap { $0 } + LoginShellPath.fallbackDirectories)
            .joined(separator: ":")
        guard let executable = LoginShellPath.resolve(command.executable, searchPath: resolvedPath) else {
            throw ACPError.launchFailed("The command '\(command.executable)' was not found.")
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = command.arguments
        process.currentDirectoryURL = workingDirectory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = resolvedPath
        for (key, value) in command.environment { environment[key] = value }
        process.environment = environment
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors

        let transport = PipeTransport(
            input: output.fileHandleForReading, output: input.fileHandleForWriting)
        let agent = ACPAgentProcess(command: command, process: process, transport: transport)
        errors.fileHandleForReading.readabilityHandler = { [weak agent] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                agent?.record(data)
            }
        }
        do {
            try process.run()
        } catch {
            errors.fileHandleForReading.readabilityHandler = nil
            await transport.close()
            throw ACPError.launchFailed("The command '\(command.executable)' could not be started.")
        }
        return agent
    }

    public var isRunning: Bool { process.isRunning }

    /// The exit status, once the process has ended.
    public var terminationStatus: Int32? { process.isRunning ? nil : process.terminationStatus }

    /// The end of the standard error of the agent (at most 16 KiB), for the message "the agent exited".
    public var errorOutputTail: String {
        lock.withLock { String(bytes: errorOutput, encoding: .utf8) ?? "" }
    }

    /// Ends the agent: closes its input, waits a little, then asks it to terminate and finally kills it.
    public func terminate(grace: Duration = .seconds(2)) async {
        await transport.close()
        if await waitForExit(grace) { return }
        process.terminate()
        if await waitForExit(grace) { return }
        kill(process.processIdentifier, SIGKILL)
    }

    private func waitForExit(_ duration: Duration) async -> Bool {
        let deadline = ContinuousClock.now + duration
        while process.isRunning {
            if ContinuousClock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    private func record(_ data: Data) {
        lock.withLock {
            errorOutput.append(contentsOf: data)
            if errorOutput.count > Self.maxErrorBytes {
                errorOutput = Array(errorOutput.suffix(Self.maxErrorBytes))
                // Do not start in the middle of a UTF-8 sequence.
                while let first = errorOutput.first, first & 0xC0 == 0x80 { errorOutput.removeFirst() }
            }
        }
    }
}
#endif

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

    /// The presets of docs/08, named the way people know the agents (Claude, not Claude Code). The commands are
    /// **not verified** against the current releases of the agents (the packages and flags change fast), so the user
    /// can edit them and the application must not rely on them.
    public static let presets: [ACPAgentCommand] = [
        ACPAgentCommand(id: "claude-code", name: "Claude", executable: "claude-agent-acp"),
        ACPAgentCommand(id: "codex", name: "ChatGPT", executable: "codex-acp"),
        ACPAgentCommand(id: "antigravity", name: "Antigravity", executable: "agy", arguments: ["acp"]),
        ACPAgentCommand(id: "copilot", name: "Copilot", executable: "copilot", arguments: ["--acp"]),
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
            // A relative path would be taken against the working directory of the application.
            guard name.hasPrefix("/") else { return nil }
            return manager.isExecutableFile(atPath: name) ? URL(fileURLWithPath: name) : nil
        }
        for directory in searchPath.split(separator: ":") where directory.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true).appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            let isFile = manager.fileExists(atPath: candidate.path, isDirectory: &isDirectory) && !isDirectory.boolValue
            if isFile && manager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    /// Directories where Homebrew and the common installers put binaries; the fallback when the shell cannot be
    /// asked.
    public static let fallbackDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    /// The directories of `fallbackDirectories` and `~/.local/bin` as a PATH: where agents are looked for until (or
    /// unless) the login shell tells the real PATH.
    public static var fallbackSearchPath: String {
        let home = NSHomeDirectory()  // `homeDirectoryForCurrentUser` is not on iOS
        return (fallbackDirectories + ["\(home)/.local/bin"]).joined(separator: ":")
    }
}

/// The environment of an agent process: that of the application without what looks like a secret. The agent gets
/// no tokens or keys the application happens to have (the user gives an agent its own in
/// `ACPAgentCommand.environment`), and Note62 never adds any.
public enum ACPAgentEnvironment {
    private static let secretWords = [
        "TOKEN", "SECRET", "PASSWORD", "PASSWD", "CREDENTIAL", "APIKEY", "API_KEY", "PRIVATE_KEY", "ACCESS_KEY",
    ]
    private static let secretPrefixes = [
        "AWS_", "AZURE_", "GITHUB_", "GH_", "ANTHROPIC_", "OPENAI_", "GEMINI_", "GOOGLE_",
    ]
    static func isSecretName(_ name: String) -> Bool {
        let upper = name.uppercased()
        if secretPrefixes.contains(where: { upper.hasPrefix($0) }) || upper.hasSuffix("_KEY") { return true }
        return secretWords.contains { upper.contains($0) }
    }

    /// - Parameters:
    ///   - base: the environment of the application.
    ///   - path: the PATH for the agent.
    ///   - command: its own variables are added last and are not filtered.
    public static func make(base: [String: String], path: String, command: ACPAgentCommand) -> [String: String] {
        var environment = base.filter { !isSecretName($0.key) }
        environment["PATH"] = path
        for (key, value) in command.environment { environment[key] = value }
        return environment
    }
}

#if os(macOS)
extension LoginShellPath {
    /// Asks the login shell of the user for its PATH (`$SHELL -l -i -c …`, so both the profile and the rc file
    /// are read). Returns `nil` when the shell fails or does not answer within `timeout` seconds.
    public static func read(shell: String? = nil, timeout: TimeInterval = 5) async -> String? {
        let shellPath = shell ?? ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: shellPath)
            process.arguments = ["-l", "-i", "-c", "printf '\(marker)%s\(marker)' \"$PATH\""]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            let reader = ShellOutputReader(handle: pipe.fileHandleForReading, continuation: continuation)
            // The answer is complete when the shell exits, not when the pipe reaches its end: a background process
            // that the startup files left running keeps the pipe open (and its end never comes).
            process.terminationHandler = { process in
                reader.finish(succeeded: process.terminationStatus == 0)
            }
            do { try process.run() } catch {
                reader.finish(succeeded: false)
                return
            }
            // A shell that does not answer in time (or ignores SIGTERM) is killed and the read gives up.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard reader.finish(succeeded: false) else { return }
                guard process.isRunning else { return }
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
    }
}

/// Collects the output of the login shell without ever blocking on the pipe, and resumes the read exactly once:
/// when the shell exits, or when the deadline passes, whichever comes first.
private final class ShellOutputReader: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var continuation: CheckedContinuation<String?, Never>?
    private var data = Data()

    init(handle: FileHandle, continuation: CheckedContinuation<String?, Never>) {
        self.handle = handle
        self.continuation = continuation
        _ = fcntl(handle.fileDescriptor, F_SETFL, fcntl(handle.fileDescriptor, F_GETFL) | O_NONBLOCK)
        // Keeps the pipe from filling up (a shell that prints a lot would block on it).
        handle.readabilityHandler = { [weak self] _ in self?.collect() }
    }

    private func collect() {
        lock.lock()
        defer { lock.unlock() }
        drain()
    }

    /// Reads what is in the pipe now (the caller holds the lock).
    private func drain() {
        guard continuation != nil else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 1_048_576 {
            let count = read(handle.fileDescriptor, &buffer, buffer.count)
            if count <= 0 { break }
            data.append(contentsOf: buffer[0..<count])
        }
    }

    /// Ends the read. Returns `false` when it had ended already.
    @discardableResult
    func finish(succeeded: Bool) -> Bool {
        lock.lock()
        guard let continuation else {
            lock.unlock()
            return false
        }
        var text: String?
        if succeeded {
            // The shell wrote its answer before it exited; it is in the pipe.
            drain()
            text = String(bytes: data, encoding: .utf8).flatMap { LoginShellPath.extract(from: $0) }
        }
        self.continuation = nil
        handle.readabilityHandler = nil
        try? handle.close()
        lock.unlock()
        continuation.resume(returning: text)
        return true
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
    /// - Parameter isDirectBuild: the direct version (`NOTE62_DIRECT`, no App Sandbox) never refuses to start an
    ///   agent because of the sandbox variable.
    public static func launch(
        _ command: ACPAgentCommand, workingDirectory: URL, searchPath: String? = nil, isDirectBuild: Bool = false
    ) async throws -> ACPAgentProcess {
        try await launch(
            command, workingDirectory: workingDirectory, searchPath: searchPath,
            applicationEnvironment: ProcessInfo.processInfo.environment, isDirectBuild: isDirectBuild)
    }

    static func launch(
        _ command: ACPAgentCommand, workingDirectory: URL, searchPath: String?,
        applicationEnvironment: [String: String], isDirectBuild: Bool = false
    ) async throws -> ACPAgentProcess {
        // The Mac App Store build runs in the App Sandbox, which forbids starting the agent (ADR 0004); the system
        // error would only say "not permitted".
        if !isDirectBuild, applicationEnvironment["APP_SANDBOX_CONTAINER_ID"] != nil {
            throw ACPError.launchFailed("Local agents cannot be started from a sandboxed application.")
        }
        var path = searchPath
        if path == nil { path = await LoginShellPath.read() }
        let resolvedPath =
            path
            ?? ([applicationEnvironment["PATH"]].compactMap { $0 } + LoginShellPath.fallbackDirectories)
            .joined(separator: ":")
        guard let executable = LoginShellPath.resolve(command.executable, searchPath: resolvedPath) else {
            throw ACPError.launchFailed("The command '\(command.executable)' was not found.")
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = command.arguments
        process.currentDirectoryURL = workingDirectory
        process.environment = ACPAgentEnvironment.make(
            base: applicationEnvironment, path: resolvedPath, command: command)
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
        // Does not wait for blocked writes (see `PipeTransport.close`), so the escalation below is always reached.
        await transport.close()
        if await waitForExit(grace) { return }
        process.terminate()
        if await waitForExit(grace) { return }
        kill(process.processIdentifier, SIGKILL)
        _ = await waitForExit(grace)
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

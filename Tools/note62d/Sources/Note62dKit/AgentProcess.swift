import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The environment an agent gets: a short list of variables of the server's own, then what the configuration of the
/// agent adds. Nothing else is inherited, above all not `NOTE62D_*` (the tokens of the server are in them).
enum ACPEnvironment {
    /// What an agent normally needs from its surroundings (a language, a time zone, a trust store, a proxy, `HOME` for
    /// the settings of the agent).
    static let inherited = [
        "PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE", "LC_MESSAGES", "TZ", "SSL_CERT_FILE",
        "SSL_CERT_DIR", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy",
    ]
    static let defaultPath = "/usr/local/bin:/usr/bin:/bin"

    static func isValidName(_ name: String) -> Bool {
        func letter(_ scalar: Unicode.Scalar) -> Bool {
            ("A"..."Z").contains(scalar) || ("a"..."z").contains(scalar) || scalar == "_"
        }
        guard let first = name.unicodeScalars.first, letter(first) else { return false }
        return name.unicodeScalars.allSatisfy { letter($0) || ("0"..."9").contains($0) }
    }

    /// The variables of one agent process. `temporary` is its own `TMPDIR`; `workingDirectory` replaces `{cwd}`.
    static func build(
        for agent: ACPAgentConfiguration, server: [String: String], temporary: String, workingDirectory: String
    ) -> [String: String] {
        var result: [String: String] = [:]
        for name in inherited { if let value = server[name] { result[name] = value } }
        if result["PATH"] == nil { result["PATH"] = defaultPath }
        for name in agent.passEnvironment where !name.hasPrefix("NOTE62D_") {
            if let value = server[name] { result[name] = value }
        }
        for (name, value) in agent.environment {
            result[name] = value.replacingOccurrences(of: "{cwd}", with: workingDirectory)
        }
        result["TMPDIR"] = temporary
        return result
    }
}

/// A process of an agent: started in a process group of its own, talked to over its standard input and output, and
/// ended for certain (docs/13): SIGTERM to the whole group, SIGKILL after the grace period, and a process that was
/// ended is always waited for, so no zombie is left. Written with `posix_spawn` because `Process` cannot make a group.
///
/// The process is started through `/bin/sh` only to change into the working folder (`posix_spawn` has no portable way
/// to do it); the shell then replaces itself with the agent (`exec`), so the agent is the process of the group.
final class AgentProcess: @unchecked Sendable {
    enum Failure: Error, CustomStringConvertible {
        case spawn(Int32)
        case writeFailed

        var description: String {
            switch self {
            case .spawn(let code): "the agent could not be started (error \(code))"
            case .writeFailed: "the agent does not read its input"
            }
        }
    }

    /// The lines of the standard output (one message each), without the newline. Ends when the output closes. A line
    /// longer than the limit, or more unread output than `maxPendingBytes`, kills the agent (``overflowed``).
    let lines: AsyncStream<Data>

    private let pid: pid_t
    private let lock = NSLock()
    private var input: Int32
    private var status: Int32?
    private var exitWaiters: [CheckedContinuation<Int32, Never>] = []
    private var pending = 0
    private var overflow = false
    private let writes = DispatchQueue(label: "note62d.agent.input")
    private let linesContinuation: AsyncStream<Data>.Continuation
    private let maxLineBytes: Int
    private let maxPendingBytes: Int

    /// Starts `agent.command` with `arguments` in `workingDirectory`, with exactly `environment`.
    ///
    /// - Parameter onError: told every line of the standard error (the diagnostics of the agent, shown in the log of
    ///   the server by the caller); the standard output is never given to it.
    init(
        command: String, arguments: [String], workingDirectory: String, environment: [String: String],
        maxLineBytes: Int, maxPendingBytes: Int = 64 * 1_048_576, onError: @escaping @Sendable (String) -> Void
    ) throws {
        self.maxLineBytes = maxLineBytes
        self.maxPendingBytes = maxPendingBytes
        let toAgent = try Self.makePipe()
        let fromAgent = try Self.makePipe()
        let errors = try Self.makePipe()
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .unbounded)
        lines = stream
        linesContinuation = continuation
        let argv =
            ["sh", "-c", "cd -- \"$1\" && shift && exec \"$@\"", "sh", workingDirectory, command] + arguments
        let spawned = Self.spawn(
            arguments: argv, environment: environment, input: toAgent.read, output: fromAgent.write,
            errors: errors.write)
        close(toAgent.read)
        close(fromAgent.write)
        close(errors.write)
        guard case .success(let child) = spawned else {
            close(toAgent.write)
            close(fromAgent.read)
            close(errors.read)
            continuation.finish()
            if case .failure(let failure) = spawned { throw failure }
            throw Failure.spawn(-1)
        }
        pid = child
        input = toAgent.write
        startReading(fromAgent.read, onLine: { [self] line in yield(line) }, finish: { continuation.finish() })
        startReading(
            errors.read, onLine: { onError(String(data: $0.prefix(2000), encoding: .utf8) ?? "(not text)") }, finish: {}
        )
        Thread.detachNewThread { [self] in reap() }
    }

    // MARK: Starting

    private static func makePipe() throws -> (read: Int32, write: Int32) {
        var descriptors: [Int32] = [0, 0]
        guard pipe(&descriptors) == 0 else { throw Failure.spawn(errno) }
        for descriptor in descriptors { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
        return (descriptors[0], descriptors[1])
    }

    private static func spawn(
        arguments: [String], environment: [String: String], input: Int32, output: Int32, errors: Int32
    ) -> Result<pid_t, Failure> {
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        #else
        var actions = posix_spawn_file_actions_t()
        var attributes = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_adddup2(&actions, input, 0)
        posix_spawn_file_actions_adddup2(&actions, output, 1)
        posix_spawn_file_actions_adddup2(&actions, errors, 2)
        // A process group of its own (so the whole tree gets the signals), the default SIGPIPE and no blocked signals
        // (the server ignores SIGPIPE, and an ignored signal stays ignored through `exec`).
        var defaults = sigset_t()
        sigemptyset(&defaults)
        sigaddset(&defaults, SIGPIPE)
        var mask = sigset_t()
        sigemptyset(&mask)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setsigmask(&attributes, &mask)
        posix_spawnattr_setpgroup(&attributes, 0)
        var flags = Int32(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
        #if canImport(Darwin)
        // Every descriptor of the server that is not named above is closed in the child.
        flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        #endif
        posix_spawnattr_setflags(&attributes, Int16(flags))

        let argv = (arguments.map { strdup($0) } + [nil])
        let envp = (environment.map { strdup("\($0.key)=\($0.value)") } + [nil])
        defer {
            for pointer in argv { free(pointer) }
            for pointer in envp { free(pointer) }
        }
        var child: pid_t = 0
        let code = posix_spawn(&child, "/bin/sh", &actions, &attributes, argv, envp)
        return code == 0 ? .success(child) : .failure(.spawn(code))
    }

    // MARK: Reading

    private func startReading(
        _ descriptor: Int32, onLine: @escaping @Sendable (Data) -> Void, finish: @escaping @Sendable () -> Void
    ) {
        let limit = maxLineBytes
        Thread.detachNewThread { [self] in
            var line = Data()
            var discarding = false
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = read(descriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { break }
                var start = 0
                while start < count {
                    let end = buffer[start..<count].firstIndex(of: 0x0A) ?? count
                    if !discarding {
                        line.append(contentsOf: buffer[start..<end])
                        if line.count > limit {
                            discarding = true
                            line.removeAll()
                            markOverflow()
                        }
                    }
                    if end < count {
                        if !discarding, !line.isEmpty { onLine(line) }
                        line.removeAll(keepingCapacity: true)
                        discarding = false
                    }
                    start = end + 1
                }
            }
            if !discarding, !line.isEmpty { onLine(line) }
            close(descriptor)
            finish()
        }
    }

    private func yield(_ line: Data) {
        let over = lock.withLock { () -> Bool in
            pending += line.count
            return pending > maxPendingBytes
        }
        linesContinuation.yield(line)
        if over { markOverflow() }
    }

    /// The consumer took a line: its bytes no longer count as waiting.
    func consumed(_ line: Data) {
        lock.withLock { pending = max(0, pending - line.count) }
    }

    private func markOverflow() {
        let first = lock.withLock { () -> Bool in
            defer { overflow = true }
            return !overflow
        }
        if first { signalGroup(SIGKILL) }
    }

    /// True when the agent wrote a line that was too long or more than the limit was waiting to be passed on.
    var overflowed: Bool { lock.withLock { overflow } }

    // MARK: Writing

    /// Writes one message and the newline. Fails when the agent has gone or closed its input.
    func send(_ message: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writes.async { [self] in
                let descriptor = lock.withLock { input }
                guard descriptor >= 0 else { return continuation.resume(throwing: Failure.writeFailed) }
                var bytes = Array(message.utf8)
                bytes.append(0x0A)
                var offset = 0
                while offset < bytes.count {
                    let written = bytes[offset...].withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
                    if written < 0 && errno == EINTR { continue }
                    guard written > 0 else { return continuation.resume(throwing: Failure.writeFailed) }
                    offset += written
                }
                continuation.resume()
            }
        }
    }

    /// Closes the standard input of the agent (what asks a well-behaved agent to finish).
    func closeInput() {
        let descriptor = lock.withLock { () -> Int32 in
            defer { input = -1 }
            return input
        }
        // On the queue of the writes, so it never closes a descriptor that is being written to.
        if descriptor >= 0 { writes.async { close(descriptor) } }
    }

    // MARK: Ending

    var hasExited: Bool { lock.withLock { status != nil } }

    /// The process is waited for as soon as it ends (so it never stays a zombie); what is left of its group is killed.
    private func reap() {
        var code: Int32 = 0
        while waitpid(pid, &code, 0) < 0 && errno == EINTR {}
        // What the agent left behind (helper processes of its own) goes with it. The group of a process that is gone
        // can only still exist if it has members, so this reaches nobody else.
        kill(-pid, SIGKILL)
        let waiters = lock.withLock { () -> [CheckedContinuation<Int32, Never>] in
            status = code
            defer { exitWaiters = [] }
            return exitWaiters
        }
        for waiter in waiters { waiter.resume(returning: code) }
    }

    /// Waits until the process has ended; returns its wait status.
    @discardableResult
    func waitForExit() async -> Int32 {
        await withCheckedContinuation { continuation in
            let done = lock.withLock { () -> Int32? in
                if let status { return status }
                exitWaiters.append(continuation)
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }

    private func signalGroup(_ signal: Int32) {
        guard !hasExited else { return }
        if kill(-pid, signal) != 0 { kill(pid, signal) }
    }

    /// Ends the agent: closes its input, SIGTERM to the group, SIGKILL when it is still there after `grace` seconds.
    /// Returns when the process has been waited for.
    func terminate(grace: TimeInterval) async {
        closeInput()
        signalGroup(SIGTERM)
        let deadline = Date().addingTimeInterval(grace)
        while !hasExited && Date() < deadline { try? await Task.sleep(for: .milliseconds(20)) }
        if !hasExited { signalGroup(SIGKILL) }
        await waitForExit()
    }
}

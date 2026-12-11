import AppKit
import Foundation

// P4 probe app. Modes (command-line arguments):
//   --probe [--vault <path>] [--home-file <path>] [--ext-dir <dir>]...
//        run the whole spawn matrix and print/write a report;
//        the vault comes from the saved security-scoped bookmark unless --vault is given
//   (folder opened through LaunchServices, e.g. `open -a SandboxProbe.app <folder>`)
//        creates a security-scoped bookmark for the folder and saves it
//   --grant-panel
//        shows an NSOpenPanel (manual route) and saves the bookmark

signal(SIGPIPE, SIG_IGN)

let argv = CommandLine.arguments
func value(of flag: String) -> String? {
    guard let i = argv.firstIndex(of: flag), i + 1 < argv.count else { return nil }
    return argv[i + 1]
}
func values(of flag: String) -> [String] {
    argv.indices.compactMap { argv[$0] == flag && $0 + 1 < argv.count ? argv[$0 + 1] : nil }
}

// MARK: Report

var reportText = ""
func emit(_ line: String = "") {
    print(line)
    fflush(stdout)
    reportText += line + "\n"
}

let supportDir: URL = {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    let dir = base.appendingPathComponent(Bundle.main.bundleIdentifier ?? "probe")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}()
let bookmarkURL = supportDir.appendingPathComponent("vault.bookmark")

func saveReport(_ name: String) {
    try? reportText.write(to: supportDir.appendingPathComponent(name), atomically: true, encoding: .utf8)
}

// MARK: Child process with line-delimited JSON-RPC over stdio

final class AgentProcess {
    private let proc = Process()
    private let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
    private let cond = NSCondition()
    private var buffer = Data()
    private var lines: [String] = []
    private var stderrData = Data()
    private var nextID = 1
    private var unixTask: NSUserUnixTask?
    private var taskArguments: [String] = []
    private var taskRunning = false
    private var taskResult = ""

    /// Runs the script through NSUserUnixTask (outside the sandbox) instead of Process.
    init(unixTask: NSUserUnixTask, arguments: [String]) {
        self.unixTask = unixTask
        self.taskArguments = arguments
        unixTask.standardInput = inPipe.fileHandleForReading
        unixTask.standardOutput = outPipe.fileHandleForWriting
        unixTask.standardError = errPipe.fileHandleForWriting
    }

    init(path: String, arguments: [String] = [], environment: [String: String]? = nil) {
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        if let environment { proc.environment = environment }
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
    }

    /// Returns nil on success, otherwise the launch error text.
    func start() -> String? {
        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            self.cond.lock()
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                self.buffer.append(data)
                while let nl = self.buffer.firstIndex(of: 0x0A) {
                    self.lines.append(String(decoding: self.buffer[..<nl], as: UTF8.self))
                    self.buffer.removeSubrange(...nl)
                }
            }
            self.cond.broadcast()
            self.cond.unlock()
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            self?.cond.lock(); self?.stderrData.append(data); self?.cond.unlock()
        }
        if let task = unixTask {
            taskRunning = true
            task.execute(withArguments: taskArguments) { [weak self] error in
                guard let self else { return }
                self.cond.lock()
                self.taskRunning = false
                self.taskResult = error.map { "NSUserUnixTask finished with error: \($0)" } ?? "NSUserUnixTask finished, exit 0"
                self.cond.broadcast()
                self.cond.unlock()
            }
            return nil
        }
        do {
            try proc.run()
            return nil
        } catch {
            let ns = error as NSError
            return "\(ns.domain) \(ns.code): \(ns.localizedDescription)"
        }
    }

    /// Sends one JSON-RPC request and waits for the matching response line.
    func request(_ method: String, _ params: [String: Any] = [:], timeout: TimeInterval = 10) -> [String: Any]? {
        let id = nextID
        nextID += 1
        let msg: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": params]
        guard let data = try? JSONSerialization.data(withJSONObject: msg) else { return nil }
        // write(contentsOf:) throws instead of raising an Obj-C exception when the child is already gone
        do { try inPipe.fileHandleForWriting.write(contentsOf: data + Data([0x0A])) } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        cond.lock()
        defer { cond.unlock() }
        while true {
            while !lines.isEmpty {
                let line = lines.removeFirst()
                if let d = line.data(using: .utf8),
                    let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                    (obj["id"] as? Int) == id
                {
                    return obj
                }
            }
            if !running && lines.isEmpty { return nil }
            if !cond.wait(until: deadline) { return nil }
        }
    }

    func finish() -> String {
        try? inPipe.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(3)
        while running && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if unixTask != nil {
            Thread.sleep(forTimeInterval: 0.2)
            cond.lock()
            let taskErr = String(decoding: stderrData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let result = taskRunning ? "still running after 3 s" : taskResult
            cond.unlock()
            return result + (taskErr.isEmpty ? "" : "\n    stderr: " + taskErr.replacingOccurrences(of: "\n", with: "\n            "))
        }
        if proc.isRunning { proc.terminate(); Thread.sleep(forTimeInterval: 0.2) }
        cond.lock()
        let err = String(decoding: stderrData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        cond.unlock()
        let why = proc.terminationReason == .uncaughtSignal ? "signal" : "exit"
        var s = "termination: \(why) \(proc.terminationStatus)"
        if !err.isEmpty { s += "\n    stderr: " + err.replacingOccurrences(of: "\n", with: "\n            ") }
        return s
    }

    /// Everything the child wrote to stdout that was not consumed as a response.
    func drainOutput() -> String {
        cond.lock(); defer { cond.unlock() }
        return (lines + [String(decoding: buffer, as: UTF8.self)]).joined(separator: "\n")
    }

    private var running: Bool {
        if unixTask == nil { return proc.isRunning }
        return taskRunning
    }
}

// MARK: Scenarios

/// Spawns an RPC agent, runs initialize + echo + probe + shutdown and prints what happened.
func runRPCAgent(_ label: String, path: String, arguments: [String] = [], env: [String: String]? = nil,
                 unixTask: NSUserUnixTask? = nil, vault: String?, homeFile: String?) {
    emit("--- \(label)")
    emit("    exec: \(path) \(arguments.joined(separator: " "))")
    let agent = unixTask.map { AgentProcess(unixTask: $0, arguments: arguments) }
        ?? AgentProcess(path: path, arguments: arguments, environment: env)
    if let err = agent.start() {
        emit("    LAUNCH FAILED: \(err)")
        return
    }
    guard let initResp = agent.request("initialize") else {
        emit("    no response to initialize (process died or silent)")
        emit("    " + agent.finish())
        return
    }
    emit("    initialize -> \(compact(initResp["result"]))")
    if let echo = agent.request("echo", ["hello": "note62", "n": 42]) {
        emit("    echo       -> \(compact(echo["result"]))")
    } else {
        emit("    echo       -> NO RESPONSE")
    }
    var params: [String: Any] = [:]
    if let vault { params["vault"] = vault }
    if let homeFile { params["homeFile"] = homeFile }
    if let probe = agent.request("probe", params, timeout: 20),
        let result = probe["result"] as? [String: Any], let checks = result["checks"] as? [[String: String]]
    {
        for c in checks { emit("    [child] \(c["name"] ?? "?"): \(c["result"] ?? "?")") }
    } else {
        emit("    probe      -> NO RESPONSE")
    }
    _ = agent.request("shutdown", timeout: 2)
    emit("    " + agent.finish())
}

func compact(_ any: Any?) -> String {
    guard let any, let d = try? JSONSerialization.data(withJSONObject: any, options: [.sortedKeys, .fragmentsAllowed]) else { return "nil" }
    return String(decoding: d, as: UTF8.self)
}

/// Runs a plain command and prints exit status, stdout and stderr (no RPC).
func runPlain(_ label: String, path: String, arguments: [String], env: [String: String]? = nil) {
    emit("--- \(label)")
    emit("    exec: \(path) \(arguments.joined(separator: " "))")
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: path)
    proc.arguments = arguments
    if let env { proc.environment = env }
    let out = Pipe(), err = Pipe()
    proc.standardOutput = out
    proc.standardError = err
    proc.standardInput = FileHandle.nullDevice
    do { try proc.run() } catch {
        let ns = error as NSError
        emit("    LAUNCH FAILED: \(ns.domain) \(ns.code): \(ns.localizedDescription)")
        return
    }
    // Read both pipes while the process runs, otherwise a chatty child fills the pipe buffer and blocks.
    let lock = NSLock()
    var outData = Data(), errData = Data()
    out.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        if d.isEmpty { h.readabilityHandler = nil; return }
        lock.lock(); outData.append(d); lock.unlock()
    }
    err.fileHandleForReading.readabilityHandler = { h in
        let d = h.availableData
        if d.isEmpty { h.readabilityHandler = nil; return }
        lock.lock(); errData.append(d); lock.unlock()
    }
    let deadline = Date().addingTimeInterval(15)
    while proc.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
    if proc.isRunning { proc.terminate(); emit("    TIMEOUT (terminated)") }
    proc.waitUntilExit()
    Thread.sleep(forTimeInterval: 0.2)  // let the handlers drain what is left
    out.fileHandleForReading.readabilityHandler = nil
    err.fileHandleForReading.readabilityHandler = nil
    lock.lock()
    let o = String(decoding: outData, as: UTF8.self)
    let e = String(decoding: errData, as: UTF8.self)
    lock.unlock()
    let why = proc.terminationReason == .uncaughtSignal ? "signal" : "exit"
    emit("    termination: \(why) \(proc.terminationStatus)")
    for l in o.split(separator: "\n").prefix(8) { emit("    stdout: \(l)") }
    for l in e.split(separator: "\n").prefix(8) { emit("    stderr: \(l)") }
}

// MARK: posix_spawn (reports the raw errno, unlike Foundation's "file doesn't exist")

func spawnTest(_ label: String, _ path: String, _ args: [String]) {
    emit("--- \(label)")
    var st = stat()
    let statText = stat(path, &st) == 0 ? "stat OK" : "stat FAILED \(Checks.errnoText())"
    let accessText = access(path, X_OK) == 0 ? "access(X_OK) OK" : "access(X_OK) FAILED \(Checks.errnoText())"
    emit("    \(path): \(statText); \(accessText)")
    var pid: pid_t = 0
    let cargs: [UnsafeMutablePointer<CChar>?] = ([path] + args).map { strdup($0) } + [nil]
    defer { cargs.forEach { free($0) } }
    // stdin from /dev/null, otherwise a child that reads stdin (the fake agent) blocks a terminal run forever
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    defer { posix_spawn_file_actions_destroy(&actions) }
    let rc = posix_spawn(&pid, path, &actions, nil, cargs, environ)
    if rc != 0 {
        emit("    posix_spawn FAILED: errno=\(rc) (\(String(cString: strerror(rc))))")
        return
    }
    var status: Int32 = 0
    // Poll with a timeout so a child that never exits cannot hang the probe.
    let spawnDeadline = Date().addingTimeInterval(15)
    while waitpid(pid, &status, WNOHANG) == 0 {
        if Date() > spawnDeadline {
            kill(pid, SIGKILL)
            waitpid(pid, &status, 0)
            emit("    TIMEOUT (killed)")
            break
        }
        Thread.sleep(forTimeInterval: 0.05)
    }
    let signaled = (status & 0x7f) != 0
    emit("    posix_spawn OK, \(signaled ? "killed by signal \(status & 0x7f)" : "exit \((status >> 8) & 0xff)")")
}

// MARK: Bookmark

func saveBookmark(for url: URL) {
    emit("grant: received folder \(url.path)")
    let started = url.startAccessingSecurityScopedResource()
    emit("grant: startAccessingSecurityScopedResource on opened URL -> \(started)")
    emit("grant: " + Checks.list(url.path))
    do {
        let data = try url.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
        try data.write(to: bookmarkURL)
        emit("grant: bookmark saved (\(data.count) bytes) to \(bookmarkURL.path)")
    } catch {
        emit("grant: BOOKMARK FAILED: \(error)")
    }
    if started { url.stopAccessingSecurityScopedResource() }
    saveReport("report-grant.txt")
}

/// Writes the wrapper script into the folder the user granted (stands in for "Install helper" with an NSOpenPanel).
func installScript(into dir: URL) {
    let started = dir.startAccessingSecurityScopedResource()
    emit("install: folder \(dir.path), startAccessing -> \(started)")
    let target = dir.appendingPathComponent("n62-run")
    do {
        try "#!/bin/zsh -l\nexec \"$@\"\n".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        emit("install: wrote \(target.path)")
    } catch {
        emit("install: FAILED: \(error)")
    }
    if started { dir.stopAccessingSecurityScopedResource() }
    saveReport("report-install.txt")
}

func resolveBookmark() -> URL? {
    guard let data = try? Data(contentsOf: bookmarkURL) else { return nil }
    var stale = false
    do {
        let url = try URL(resolvingBookmarkData: data, options: .withSecurityScope, relativeTo: nil, bookmarkDataIsStale: &stale)
        emit("bookmark: resolved \(url.path) (stale=\(stale))")
        return url
    } catch {
        emit("bookmark: RESOLVE FAILED: \(error)")
        return nil
    }
}

// MARK: Probe

func runProbe() {
    let env = ProcessInfo.processInfo.environment
    let home = Checks.realHome
    let bundle = Bundle.main.bundleURL.path
    emit("# SandboxProbe report \(ISO8601DateFormatter().string(from: Date()))")
    emit("bundle id: \(Bundle.main.bundleIdentifier ?? "?")")
    emit("sandboxed (APP_SANDBOX_CONTAINER_ID): \(env["APP_SANDBOX_CONTAINER_ID"] ?? "no")")
    emit("PATH: \(env["PATH"] ?? "?")")
    emit("HOME: \(env["HOME"] ?? "?"), real home: \(home)")

    var vaultPath = value(of: "--vault")
    var scoped: URL?
    if vaultPath == nil, let url = resolveBookmark() {
        let ok = url.startAccessingSecurityScopedResource()
        emit("bookmark: startAccessingSecurityScopedResource -> \(ok)")
        scoped = url
        vaultPath = url.path
    }
    let homeFile = value(of: "--home-file")
    emit("vault: \(vaultPath ?? "(none)")")
    emit()

    emit("=== parent process itself ===")
    for (name, result) in Checks.all(vault: vaultPath, homeFile: homeFile) { emit("[parent] \(name): \(result)") }
    emit()

    emit("=== RPC agents over stdio ===")
    let helpers = bundle + "/Contents/Helpers"
    let augmentedPath = "/opt/homebrew/bin:\(home)/.local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
    var augmented = env
    augmented["PATH"] = augmentedPath

    for dir in values(of: "--ext-dir") {
        runRPCAgent("outside bundle, no entitlements (\(dir))", path: dir + "/n62-agent-plain", vault: vaultPath, homeFile: homeFile)
        runRPCAgent("outside bundle, sandbox+inherit (\(dir))", path: dir + "/n62-agent-inherit", vault: vaultPath, homeFile: homeFile)
    }
    runRPCAgent("in bundle Helpers/, sandbox+inherit", path: helpers + "/n62-agent-inherit", vault: vaultPath, homeFile: homeFile)
    runRPCAgent("in bundle Helpers/, no entitlements", path: helpers + "/n62-agent-plain", vault: vaultPath, homeFile: homeFile)
    runRPCAgent("in bundle Helpers/, sandbox without inherit", path: helpers + "/n62-agent-sandbox-only", vault: vaultPath, homeFile: homeFile)

    let script = bundle + "/Contents/Resources/agent.js"
    runRPCAgent("npm-style script, shebang `env node`, PATH as inherited", path: script, vault: vaultPath, homeFile: homeFile)
    runRPCAgent("npm-style script, shebang `env node`, PATH extended with Homebrew and ~/.local/bin", path: script, env: augmented, vault: vaultPath, homeFile: homeFile)
    runRPCAgent("Homebrew node (/opt/homebrew/bin/node) running the script", path: "/opt/homebrew/bin/node", arguments: [script], vault: vaultPath, homeFile: homeFile)
    emit()

    emit("=== exec outside the bundle (posix_spawn, raw errno) ===")
    let firstExt = values(of: "--ext-dir").first ?? "/nonexistent"
    spawnTest("fake agent outside bundle, no entitlements", firstExt + "/n62-agent-plain", [])
    spawnTest("fake agent outside bundle, sandbox+inherit", firstExt + "/n62-agent-inherit", [])
    spawnTest("Homebrew node (symlink to Cellar)", "/opt/homebrew/bin/node", ["--version"])
    spawnTest("~/.local/bin/claude (symlink to Developer ID binary)", home + "/.local/bin/claude", ["--version"])
    spawnTest("system binary /usr/bin/true", "/usr/bin/true", [])
    // Copy a helper into the container's Application Support and run it from there.
    let copy = supportDir.appendingPathComponent("n62-agent-copy")
    try? FileManager.default.removeItem(at: copy)
    do {
        try FileManager.default.copyItem(atPath: helpers + "/n62-agent-plain", toPath: copy.path)
        spawnTest("copy of the no-entitlements helper inside the container", copy.path, [])
    } catch { emit("copy into container failed: \(error)") }
    emit()

    emit("=== real agent binary re-signed ad hoc with sandbox+inherit, outside the bundle ===")
    spawnTest("claude-inherit in \(firstExt)", firstExt + "/claude-inherit", ["--version"])
    emit()

    emit("=== real CLI binaries from the user's PATH (version only) ===")
    runPlain("~/.local/bin/claude --version", path: home + "/.local/bin/claude", arguments: ["--version"])
    runPlain("/opt/homebrew/bin/node --version", path: "/opt/homebrew/bin/node", arguments: ["--version"])
    runPlain("/opt/homebrew/bin/gh --version", path: "/opt/homebrew/bin/gh", arguments: ["--version"])
    runPlain("/usr/bin/env claude --version (inherited PATH)", path: "/usr/bin/env", arguments: ["claude", "--version"])
    runPlain("/usr/bin/env claude --version (extended PATH)", path: "/usr/bin/env", arguments: ["claude", "--version"], env: augmented)
    emit()

    emit("=== PATH discovery through the user's login shell ===")
    runPlain("zsh -l -c (login shell)", path: "/bin/zsh", arguments: ["-l", "-c", "echo HOME=$HOME; echo PATH=$PATH; command -v node claude gh"])
    runPlain("zsh -l -i -c (login+interactive)", path: "/bin/zsh", arguments: ["-l", "-i", "-c", "echo PATH=$PATH; command -v node claude gh"])
    runPlain("zsh with HOME=real home, -l -c", path: "/bin/zsh", arguments: ["-l", "-c", "echo PATH=$PATH; command -v node claude gh"],
             env: env.merging(["HOME": home]) { $1 })
    var minimal = env
    minimal["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    runPlain("/usr/bin/env node --version, PATH as after a Finder/Dock launch", path: "/usr/bin/env", arguments: ["node", "--version"], env: minimal)
    runPlain("zsh -l -c with a Finder/Dock-like PATH", path: "/bin/zsh", arguments: ["-l", "-c", "echo PATH=$PATH; command -v node claude gh"], env: minimal)
    emit()

    emit("=== system tools (network through a child process) ===")
    runPlain("/usr/bin/curl https://example.com", path: "/usr/bin/curl",
             arguments: ["-sS", "-m", "6", "-o", "/dev/null", "-w", "HTTP %{http_code}", "https://example.com"])
    runPlain("/bin/ls <vault>", path: "/bin/ls", arguments: [vaultPath ?? "/nonexistent"])
    emit()

    emit("=== NSUserUnixTask: wrapper script from ~/Library/Application Scripts/<bundle id>/ ===")
    if let scriptsDir = try? FileManager.default.url(for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false) {
        let wrapper = scriptsDir.appendingPathComponent("n62-run")
        emit("scripts dir: \(scriptsDir.path)")
        func makeTask() -> NSUserUnixTask? {
            do { return try NSUserUnixTask(url: wrapper) } catch {
                emit("    NSUserUnixTask init FAILED: \(error)")
                return nil
            }
        }
        if let task = makeTask() {
            runRPCAgent("unsandboxed wrapper -> fake agent outside the bundle", path: wrapper.path,
                        arguments: [values(of: "--ext-dir").first.map { $0 + "/n62-agent-plain" } ?? "/nonexistent"],
                        unixTask: task, vault: vaultPath, homeFile: homeFile)
        }
        if let task = makeTask() {
            runRPCAgent("unsandboxed wrapper (login shell PATH) -> npm-style script via env node", path: wrapper.path,
                        arguments: [bundle + "/Contents/Resources/agent.js"], unixTask: task, vault: vaultPath, homeFile: homeFile)
        }
        if let task = makeTask() {
            emit("--- unsandboxed wrapper -> claude --version, login-shell PATH")
            let agent = AgentProcess(unixTask: task, arguments: ["/bin/zsh", "-c", "echo PATH=$PATH | cut -c1-120; command -v node claude gh; claude --version"])
            if let err = agent.start() { emit("    LAUNCH FAILED: \(err)") }
            emit("    " + agent.finish())
            for l in agent.drainOutput().split(separator: "\n") { emit("    stdout: \(l)") }
        }
    } else {
        emit("no Application Scripts directory available")
    }
    emit()

    if let url = scoped {
        emit("=== negative control: parent stops accessing the scoped resource, child started afterwards ===")
        url.stopAccessingSecurityScopedResource()
        runRPCAgent("bundle sandbox+inherit after stopAccessing", path: helpers + "/n62-agent-inherit", vault: vaultPath, homeFile: nil)
    }
    saveReport("report-probe.txt")
}

// MARK: App

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if argv.contains("--probe") {
            DispatchQueue.global().async {
                runProbe()
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        } else if argv.contains("--grant-panel") {
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.message = String(localized: "grant.panel.message")
            if panel.runModal() == .OK, let url = panel.url { saveBookmark(for: url) }
            NSApp.terminate(nil)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { NSApp.terminate(nil) }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if argv.contains("--install-script") { installScript(into: url) } else { saveBookmark(for: url) }
        }
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = Delegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

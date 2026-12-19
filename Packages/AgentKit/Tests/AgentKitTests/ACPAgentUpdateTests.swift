import Foundation
import Testing

@testable import AgentKit

private final class MemoryStorage: ACPAgentUpdateStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    func string(forKey key: String) -> String? { lock.withLock { values[key] as? String } }
    func double(forKey key: String) -> Double? { lock.withLock { values[key] as? Double } }
    func set(_ value: String, forKey key: String) { lock.withLock { values[key] = value } }
    func set(_ value: Double, forKey key: String) { lock.withLock { values[key] = value } }
}

/// A forged registry: it answers with what the test says and counts the questions. No network.
private final class FakeRegistry: NpmRegistryClient, @unchecked Sendable {
    private let lock = NSLock()
    private var answer: String?
    private var asked: [String] = []
    init(_ answer: String?) { self.answer = answer }
    var requests: [String] { lock.withLock { asked } }
    func reply(_ value: String?) { lock.withLock { answer = value } }
    func latestVersion(of package: String) async -> String? {
        lock.withLock {
            asked.append(package)
            return answer
        }
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var time = Date(timeIntervalSince1970: 1_800_000_000)
    var date: Date { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time.addTimeInterval(seconds) } }
}

@Suite struct ACPAgentUpdateTests {
    private let claude = ACPAgentCommand(id: "claude-code", name: "Claude", executable: "claude-agent-acp")

    private typealias Checker = ACPAgentUpdateChecker

    private func checker(_ reg: FakeRegistry, _ mem: MemoryStorage = .init(), _ clk: FakeClock = .init()) -> Checker {
        Checker(registry: reg, storage: mem, now: { clk.date })
    }

    // MARK: Versions

    @Test(arguments: [
        ("1.2.3", "1.2.4", true), ("1.2.3", "1.3.0", true), ("1.9.9", "2.0.0", true), ("0.9.0", "0.10.0", true),
        ("1.2.3", "1.2.3", false), ("1.2.4", "1.2.3", false), ("2.0.0", "1.99.99", false),
    ])
    func comparesBySemver(older: String, newer: String, isLess: Bool) throws {
        let lhs = try #require(ACPSemanticVersion(older))
        let rhs = try #require(ACPSemanticVersion(newer))
        #expect((lhs < rhs) == isLess)
    }

    @Test(arguments: ["1.2.3-beta.1", "1.2", "1.2.3.4", "a.b.c", "", "1..3", "-1.2.3", "1.2.x"])
    func ignoresWhatIsNotAPlainVersion(text: String) {
        #expect(ACPSemanticVersion(text) == nil)
    }

    @Test func acceptsAPrefixAndBuildMetadata() {
        #expect(ACPSemanticVersion("v1.2.3") == ACPSemanticVersion("1.2.3+abc"))
    }

    // MARK: Command to package

    @Test func presetsMapToTheirPackages() {
        let presets = Dictionary(uniqueKeysWithValues: ACPAgentCommand.presets.map { ($0.id, $0) })
        #expect(ACPAgentPackages.package(for: presets["claude-code"]!) == "@agentclientprotocol/claude-agent-acp")
        #expect(ACPAgentPackages.package(for: presets["codex"]!) == "@agentclientprotocol/codex-acp")
        #expect(ACPAgentPackages.package(for: presets["antigravity"]!) == nil)
        #expect(ACPAgentPackages.package(for: presets["copilot"]!) == nil)
    }

    @Test func customCommandsAreNotChecked() {
        var custom = claude
        custom.executable = "my-acp"
        #expect(ACPAgentPackages.package(for: custom) == nil)
        custom = claude
        custom.arguments = ["--flag"]
        #expect(ACPAgentPackages.package(for: custom) == nil)
        custom = ACPAgentCommand(
            id: "n", name: "n", executable: "npx", arguments: ["-y", "@agentclientprotocol/codex-acp@2.0.0"])
        #expect(ACPAgentPackages.package(for: custom) == nil)
        custom = ACPAgentCommand(id: "n", name: "n", executable: "node", arguments: ["/opt/tools/other.js"])
        #expect(ACPAgentPackages.package(for: custom) == nil)
    }

    /// The shapes in which the application can hold the command of a preset: the Finder gives no PATH of the shell,
    /// so the program may be an absolute path (Homebrew, npm prefix) or run through `node` and `npx` (#855).
    @Test func presetsAreRecognisedInEveryShapeOfTheCommand() {
        let codex = "@agentclientprotocol/codex-acp"
        func command(_ executable: String, _ arguments: [String] = []) -> ACPAgentCommand {
            ACPAgentCommand(id: "c", name: "c", executable: executable, arguments: arguments)
        }
        #expect(ACPAgentPackages.package(for: command("codex-acp")) == codex)
        #expect(ACPAgentPackages.package(for: command("/opt/homebrew/bin/codex-acp")) == codex)
        #expect(ACPAgentPackages.package(for: command("/usr/local/lib/node_modules/.bin/codex-acp")) == codex)
        let script = "/opt/homebrew/lib/node_modules/@agentclientprotocol/codex-acp/dist/index.js"
        #expect(ACPAgentPackages.package(for: command("/opt/homebrew/bin/node", [script])) == codex)
        #expect(ACPAgentPackages.package(for: command("npx", ["-y", codex])) == codex)
        #expect(ACPAgentPackages.package(for: command("/opt/homebrew/bin/npx", [codex + "@latest"])) == codex)
        #expect(
            ACPAgentPackages.package(for: command("/opt/homebrew/bin/claude-agent-acp"))
                == "@agentclientprotocol/claude-agent-acp")
    }

    @Test func theInstalledVersionComesFromThePackageBehindTheLink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("n62-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let package = root.appendingPathComponent("lib/node_modules/@agentclientprotocol/codex-acp")
        try FileManager.default.createDirectory(
            at: package.appendingPathComponent("dist"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try Data(#"{"name":"@agentclientprotocol/codex-acp","version":"2.12.0"}"#.utf8).write(
            to: package.appendingPathComponent("package.json"))
        let script = package.appendingPathComponent("dist/index.js")
        try Data("#!/usr/bin/env node\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let link = root.appendingPathComponent("bin/codex-acp")
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: "../lib/node_modules/@agentclientprotocol/codex-acp/dist/index.js")

        let bare = ACPAgentCommand(id: "codex", name: "ChatGPT", executable: "codex-acp")
        let absolute = ACPAgentCommand(id: "codex", name: "ChatGPT", executable: link.path)
        let viaNode = ACPAgentCommand(id: "codex", name: "ChatGPT", executable: "node", arguments: [script.path])
        #expect(
            ACPAgentPackages.installedVersion(of: bare, searchPath: root.appendingPathComponent("bin").path) == "2.12.0"
        )
        #expect(ACPAgentPackages.installedVersion(of: absolute, searchPath: "/nonexistent") == "2.12.0")
        #expect(ACPAgentPackages.installedVersion(of: viaNode, searchPath: "/nonexistent") == "2.12.0")
        #expect(ACPAgentPackages.installedVersion(of: bare, searchPath: "/nonexistent") == nil)
        let relative = ACPAgentCommand(
            id: "codex", name: "ChatGPT", executable: "node",
            arguments: ["lib/node_modules/@agentclientprotocol/codex-acp/dist/index.js"])
        #expect(ACPAgentPackages.installedVersion(of: relative, searchPath: "/nonexistent") == nil)
        #expect(
            ACPAgentPackages.installedVersion(of: relative, searchPath: "/nonexistent", workingDirectory: root)
                == "2.12.0")
    }

    @Test func anAbsolutePathGetsTheNoticeAndTheSkipsHaveReasons() async {
        let registry = FakeRegistry("2.16.1")
        let checker = ACPAgentUpdateChecker(registry: registry, storage: MemoryStorage())
        let absolute = ACPAgentCommand(id: "codex", name: "ChatGPT", executable: "/opt/homebrew/bin/codex-acp")
        let notice = await checker.notice(for: absolute, installedVersion: "2.12.0")
        #expect(notice?.latest == "2.16.1")
        let mine = ACPAgentCommand(id: "x", name: "x", executable: "my-acp")
        #expect(await checker.outcome(for: mine, installedVersion: "1.0.0") == .skipped(.notNpmPreset))
        #expect(await checker.outcome(for: absolute, installedVersion: nil) == .skipped(.noInstalledVersion))
        #expect(await checker.outcome(for: absolute, installedVersion: "2.16.1") == .skipped(.upToDate))
        registry.reply(nil)
        let other = ACPAgentUpdateChecker(registry: registry, storage: MemoryStorage())
        #expect(await other.outcome(for: absolute, installedVersion: "2.12.0") == .skipped(.registryUnavailable))
    }

    @Test func installCommandNamesThePackage() {
        #expect(ACPAgentPackages.installCommand(for: "@a/b") == "npm install -g @a/b@latest")
    }

    // MARK: Registry

    @Test func registryAddressEscapesTheScope() {
        #expect(
            NpmRegistry.latestURL(of: "@agentclientprotocol/codex-acp")?.absoluteString
                == "https://registry.npmjs.org/@agentclientprotocol%2Fcodex-acp/latest")
        #expect(NpmRegistry.latestURL(of: "a b") == nil)
    }

    @Test func parsesTheAnswerOfTheRegistry() {
        #expect(NpmRegistry.parseLatest(Data(#"{"name":"x","version":"0.118.1","dist":{}}"#.utf8)) == "0.118.1")
        #expect(NpmRegistry.parseLatest(Data(#"{"name":"x"}"#.utf8)) == nil)
        #expect(NpmRegistry.parseLatest(Data("not json".utf8)) == nil)
        #expect(NpmRegistry.parseLatest(Data("[]".utf8)) == nil)
    }

    // MARK: Notice

    @Test func offersANewerVersion() async {
        let notice = await checker(FakeRegistry("0.119.0")).notice(for: claude, installedVersion: "0.118.1")
        #expect(
            notice
                == ACPAgentUpdateNotice(
                    package: "@agentclientprotocol/claude-agent-acp", installed: "0.118.1", latest: "0.119.0"))
        #expect(notice?.installCommand == "npm install -g @agentclientprotocol/claude-agent-acp@latest")
    }

    @Test func staysQuietWhenNotOlder() async {
        #expect(await checker(FakeRegistry("0.118.1")).notice(for: claude, installedVersion: "0.118.1") == nil)
        #expect(await checker(FakeRegistry("0.118.1")).notice(for: claude, installedVersion: "0.200.0") == nil)
    }

    @Test func ignoresPreReleasesOnEitherSide() async {
        #expect(await checker(FakeRegistry("0.120.0-beta.1")).notice(for: claude, installedVersion: "0.118.1") == nil)
        #expect(await checker(FakeRegistry("0.120.0")).notice(for: claude, installedVersion: "0.118.1-rc.1") == nil)
    }

    @Test func staysQuietWithoutAnInstalledVersionOrForOtherAgents() async {
        let registry = FakeRegistry("9.0.0")
        let checker = checker(registry)
        #expect(await checker.notice(for: claude, installedVersion: nil) == nil)
        var custom = claude
        custom.executable = "/usr/local/bin/my-acp"
        #expect(await checker.notice(for: custom, installedVersion: "0.1.0") == nil)
        #expect(registry.requests.isEmpty)
    }

    @Test func aFailedRequestShowsNothing() async {
        #expect(await checker(FakeRegistry(nil)).notice(for: claude, installedVersion: "0.1.0") == nil)
        #expect(await checker(FakeRegistry("garbage")).notice(for: claude, installedVersion: "0.1.0") == nil)
    }

    // MARK: Interval of 24 hours

    @Test func asksAtMostOnceADayPerPackage() async {
        let registry = FakeRegistry("0.119.0")
        let clock = FakeClock()
        let checker = checker(registry, MemoryStorage(), clock)
        _ = await checker.notice(for: claude, installedVersion: "0.118.1")
        clock.advance(ACPAgentUpdateChecker.interval - 60)
        let again = await checker.notice(for: claude, installedVersion: "0.118.1")
        #expect(registry.requests.count == 1)
        #expect(again?.latest == "0.119.0")  // the remembered answer
        clock.advance(120)
        _ = await checker.notice(for: claude, installedVersion: "0.118.1")
        #expect(registry.requests.count == 2)
    }

    @Test func eachPackageHasItsOwnInterval() async {
        let registry = FakeRegistry("9.0.0")
        let checker = checker(registry)
        let codex = ACPAgentCommand(id: "codex", name: "ChatGPT", executable: "codex-acp")
        _ = await checker.notice(for: claude, installedVersion: "0.1.0")
        _ = await checker.notice(for: codex, installedVersion: "0.1.0")
        #expect(
            registry.requests == ["@agentclientprotocol/claude-agent-acp", "@agentclientprotocol/codex-acp"])
    }

    @Test func aFailedAttemptIsNotRepeatedWithinTheDay() async {
        let registry = FakeRegistry(nil)
        let checker = checker(registry)
        _ = await checker.notice(for: claude, installedVersion: "0.1.0")
        registry.reply("9.0.0")
        #expect(await checker.notice(for: claude, installedVersion: "0.1.0") == nil)
        #expect(registry.requests.count == 1)
    }

    // MARK: Closing the card

    @Test func aClosedVersionIsNotOfferedAgainButANewerOneIs() async throws {
        let registry = FakeRegistry("0.119.0")
        let clock = FakeClock()
        let checker = checker(registry, MemoryStorage(), clock)
        let notice = try #require(await checker.notice(for: claude, installedVersion: "0.118.1"))
        checker.dismiss(notice)
        #expect(await checker.notice(for: claude, installedVersion: "0.118.1") == nil)
        clock.advance(ACPAgentUpdateChecker.interval + 1)
        registry.reply("0.119.0")
        #expect(await checker.notice(for: claude, installedVersion: "0.118.1") == nil)
        clock.advance(ACPAgentUpdateChecker.interval + 1)
        registry.reply("0.120.0")
        #expect(await checker.notice(for: claude, installedVersion: "0.118.1")?.latest == "0.120.0")
    }
}

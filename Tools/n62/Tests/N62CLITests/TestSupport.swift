import Foundation
import VaultKit

@testable import N62CLI

/// Collects what a command writes.
final class Capture: @unchecked Sendable {
    private let lock = NSLock()
    private var out = ""
    private var err = ""
    private var secrets: [String]
    private(set) var prompts: [String] = []

    init(secrets: [String]) { self.secrets = secrets }

    func appendOut(_ text: String) { lock.withLock { out += text } }
    func appendErr(_ text: String) { lock.withLock { err += text } }
    var standardOutput: String { lock.withLock { out } }
    var standardError: String { lock.withLock { err } }

    func nextSecret(prompt: String) -> String? {
        lock.withLock {
            prompts.append(prompt)
            return secrets.isEmpty ? nil : secrets.removeFirst()
        }
    }
}

struct RunResult {
    var code: Int32
    var out: String
    var err: String
    var prompts: [String]

    /// The standard output parsed as one JSON object.
    func json() throws -> [String: Any] {
        let object = try JSONSerialization.jsonObject(with: Data(out.utf8))
        guard let dictionary = object as? [String: Any] else { throw TestError("the output is not a JSON object") }
        return dictionary
    }
}

struct TestError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}

/// Runs `n62` in process.
func n62(
    _ arguments: [String], variables: [String: String] = [:], secrets: [String] = [], interactive: Bool = false,
    whilePrompting: (@Sendable () -> Void)? = nil,
    now: Date = Date(timeIntervalSince1970: 1_800_000_000), timeZone: TimeZone = TimeZone(identifier: "UTC") ?? .current
) async -> RunResult {
    let capture = Capture(secrets: secrets)
    let environment = CLIEnvironment(
        standardOutput: { capture.appendOut($0) }, standardError: { capture.appendErr($0) }, variables: variables,
        isInteractive: interactive,
        readSecret: {
            whilePrompting?()
            return capture.nextSecret(prompt: $0)
        }, now: { now }, timeZone: timeZone)
    let code = await N62Runner.run(arguments, environment: environment)
    return RunResult(code: code, out: capture.standardOutput, err: capture.standardError, prompts: capture.prompts)
}

/// A temporary copy of `Fixtures/SampleVault` and a folder for its index.
final class Workspace {
    let base: URL
    let vault: URL
    let indexDirectory: URL

    init() throws {
        base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appendingPathComponent("n62-\(UUID().uuidString)", isDirectory: true)
        vault = base.appendingPathComponent("vault", isDirectory: true)
        indexDirectory = base.appendingPathComponent("index", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: Workspace.sampleVault, to: vault)
        _ = try Vault.open(at: vault)  // creates .note62/vault.json, as the app does when it opens a vault
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    /// `Fixtures/SampleVault` of the repository (this file is `Tools/n62/Tests/N62CLITests/TestSupport.swift`).
    static var sampleVault: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("Fixtures/SampleVault", isDirectory: true)
    }

    var vaultPath: String { vault.path }

    /// `["--index-dir", ...]` so that tests never touch the real Application Support.
    var indexArguments: [String] { ["--index-dir", indexDirectory.path] }

    func path(_ relative: String) -> String { vault.appendingPathComponent(relative).path }

    func write(_ relative: String, _ text: String) throws {
        let url = vault.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: path(relative)) }

    func read(_ relative: String) throws -> String {
        try String(contentsOf: vault.appendingPathComponent(relative), encoding: .utf8)
    }
}

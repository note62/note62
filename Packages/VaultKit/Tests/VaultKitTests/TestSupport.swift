import Foundation

@testable import VaultKit

/// A fresh temporary folder, removed with `cleanup()`.
struct TempFolder {
    let url: URL

    init(_ label: String = "vault") throws {
        // Resolve symlinks (/var -> /private/var on macOS) so paths compare equal to what watchers report.
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
        url = base.appendingPathComponent("vaultkit-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: url)
    }

    func path(_ relative: String) -> String { url.path + "/" + relative }

    func write(_ relative: String, _ text: String = "x\n") throws {
        try writeData(relative, Data(text.utf8))
    }

    func writeData(_ relative: String, _ data: Data) throws {
        let file = URL(fileURLWithPath: path(relative))
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    func mkdir(_ relative: String) throws {
        try FileManager.default.createDirectory(atPath: path(relative), withIntermediateDirectories: true)
    }

    func symlink(_ relative: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: path(relative), withDestinationPath: target)
    }

    func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: path(relative)) }

    func read(_ relative: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path(relative))) }
}

/// Runs `body` with a temporary vault and removes it afterwards.
func withVault<T>(
    ignore: IgnoreRules? = nil, _ body: (Vault, TempFolder) throws -> T
) throws -> T {
    let folder = try TempFolder()
    defer { folder.cleanup() }
    return try body(Vault.open(at: folder.url, ignore: ignore), folder)
}

/// Thread-safe collector of watcher batches with event-driven waiting (no fixed sleeps).
final class ChangeCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let signal = DispatchSemaphore(value: 0)
    private var changes: [VaultChange] = []

    var handler: @Sendable ([VaultChange]) -> Void {
        { [self] batch in
            lock.lock()
            changes += batch
            lock.unlock()
            signal.signal()
        }
    }

    var all: [VaultChange] {
        lock.lock()
        defer { lock.unlock() }
        return changes
    }

    /// Waits until `predicate` holds for the collected changes; false on timeout.
    func wait(timeout: TimeInterval = 10, until predicate: ([VaultChange]) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if predicate(all) { return true }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return false }
            _ = signal.wait(timeout: .now() + remaining)
        }
    }

    func waitFor(_ change: VaultChange, timeout: TimeInterval = 10) -> Bool {
        wait(timeout: timeout) { $0.contains(change) }
    }
}

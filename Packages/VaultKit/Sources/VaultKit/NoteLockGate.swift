import Foundation

/// The notes that are being locked (encrypted in place, docs/16) right now, and the writes that are running.
///
/// A note that is being locked is replaced by its encrypted file, so whatever is written to the plain file meanwhile
/// is lost (or, worse, a plain copy appears next to the encrypted one). The gate is part of ``Vault`` and every note
/// write goes through it, so no writer (editor, backlinks, agent proposals, MCP, views, notifications) can forget the
/// check. It is shared by every ``Vault`` value (and so every window) opened on the same folder.
///
/// Atomicity: a writer registers itself as running under the same mutex that the locking uses to add a path, so a
/// write either started before the path was added (and ``waitForWriters(of:)`` waits for it) or is refused.
public final class NoteLockGate: @unchecked Sendable {
    private let condition = NSCondition()
    /// How many lockings hold each note: two windows may lock the same note, and the one that ends first must not
    /// let the other's note be written.
    private var locking: [String: Int] = [:]
    private var running: [String: Int] = [:]

    private static let registryLock = NSLock()
    nonisolated(unsafe) private static var registry: [String: NoteLockGate] = [:]

    /// The gate of the vault folder `root` (one per standardized path, for the life of the process).
    static func shared(forRoot root: URL) -> NoteLockGate {
        let key = root.standardizedFileURL.path
        registryLock.lock()
        defer { registryLock.unlock() }
        if let gate = registry[key] { return gate }
        let gate = NoteLockGate()
        registry[key] = gate
        return gate
    }

    /// The notes being locked (normalized paths).
    public var paths: Set<String> {
        condition.lock()
        defer { condition.unlock() }
        return Set(locking.keys)
    }

    /// Whether the note at `path` is being locked.
    public func isLocking(_ path: String) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return locking[VaultPath.normalized(path)] != nil
    }

    /// Marks notes as being locked: from now on every write to them is refused with
    /// ``VaultError/noteBeingLocked(_:)``. A write that is already running is not interrupted; call
    /// ``waitForWriters(of:)`` (off the main thread) before the files are read for encryption. Every `begin` is
    /// matched by one ``end(_:)`` of the same paths.
    public func begin(_ paths: some Sequence<String>) {
        condition.lock()
        for key in Set(paths.map(VaultPath.normalized)) { locking[key, default: 0] += 1 }
        condition.unlock()
    }

    /// Ends one locking of the notes: they can be written again when no other locking holds them.
    public func end(_ paths: some Sequence<String>) {
        condition.lock()
        for key in Set(paths.map(VaultPath.normalized)) {
            let left = (locking[key] ?? 1) - 1
            locking[key] = left > 0 ? left : nil
        }
        condition.unlock()
    }

    /// Blocks until no write to any of `paths` is running. Writes that start later are refused, so what the caller
    /// reads afterwards is final. Waits only for writes that are already in progress (short), never for new ones.
    public func waitForWriters(of paths: some Sequence<String>) {
        let keys = paths.map(VaultPath.normalized)
        condition.lock()
        while keys.contains(where: { (running[$0] ?? 0) > 0 }) { condition.wait() }
        condition.unlock()
    }

    /// Runs a write to the file at `path`, unless it is being locked (``VaultError/noteBeingLocked(_:)``): for every
    /// writer that does not go through the note API of ``Vault`` (the synchronization writes files by itself).
    public func write<T>(to path: String, _ body: () throws -> T) throws -> T {
        try startWriting(path)
        defer { endWriting(path) }
        return try body()
    }

    /// Like ``write(to:_:)`` for what waits while it runs: a version of the note that goes to its history. A locking
    /// that begins meanwhile waits for it, so what it cleans afterwards is all there is.
    public func writing<T: Sendable>(to path: String, _ body: @Sendable () async throws -> T) async throws -> T {
        try startWriting(path)
        defer { endWriting(path) }
        return try await body()
    }

    private func startWriting(_ path: String) throws {
        let key = VaultPath.normalized(path)
        condition.lock()
        if locking[key] != nil {
            condition.unlock()
            throw VaultError.noteBeingLocked(path)
        }
        running[key, default: 0] += 1
        condition.unlock()
    }

    private func endWriting(_ path: String) {
        let key = VaultPath.normalized(path)
        condition.lock()
        let left = (running[key] ?? 1) - 1
        running[key] = left > 0 ? left : nil
        condition.broadcast()
        condition.unlock()
    }
}

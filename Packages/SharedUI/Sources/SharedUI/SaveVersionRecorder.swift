import Foundation
import MCPKit
import SyncKit
import VaultKit

/// Keeps a version of a note when the editor saves it (docs/06, "Historie verzí"): the history decides by its own
/// interval (10 minutes per file) whether the save leaves a version. It works with or without synchronization, since
/// the history is the one instance of the folder (``SharedVersionHistories``).
///
/// Never in the way of the save: the version is written off the main thread after the file was written, and a failure
/// of the history is dropped (the file is already safe).
public struct SaveVersionRecorder: Sendable {
    private let history: StoredVersionHistory
    /// How long the write waits before it starts (tests make a save that is late; zero otherwise).
    var startDelay = Duration.zero

    public init(history: StoredVersionHistory) {
        self.history = history
    }

    /// The history folder of a vault, shared with the synchronization and the write tools of the MCP server.
    public init(directory: URL, deviceName: String) {
        self.init(history: SharedVersionHistories.history(directory: directory, deviceName: deviceName))
    }

    /// Hands the text that was stored for `path` to the history; returns the task so a test can wait for it. The task
    /// is remembered until it ends, so that forgetting versions can wait for the writes that are on their way.
    @discardableResult
    public func record(path: String, text: String) -> Task<Void, Never> {
        let history = history
        let data = Data(text.utf8)
        let delay = startDelay
        return PendingRecords.shared.start(for: history) {
            if delay > .zero { try? await Task.sleep(for: delay) }
            _ = try? await history.recordSave(path: path, data: data)
        }
    }

    /// Runs `work` (writes to `history`) off the main thread as a write that ``drain(_:)`` and forgetting versions
    /// wait for, like the saves handed over. It is registered before this returns, so a locking that starts after the
    /// call forgets what `work` keeps.
    static func tracked(
        _ history: StoredVersionHistory, _ work: @escaping @Sendable () async throws -> Void
    ) -> Task<Void, Error> {
        let task = Task.detached(priority: .userInitiated) { try await work() }
        _ = PendingRecords.shared.start(for: history) { _ = try? await task.value }
        return task
    }

    /// Waits for the saves of the history that were handed over and have not ended (before its paths are moved).
    static func drain(_ history: StoredVersionHistory) async {
        await PendingRecords.shared.drain(history)
    }

    /// Forgets the versions this recorder kept of notes that are being locked with a password: their plain text must
    /// not stay in the history (docs/16), also in a vault without synchronization (which would seal the others
    /// itself, `SyncEngine.sealOwnLock`). Throws when it cannot be done, so the locking is refused.
    func forgetVersions(of paths: [String]) async throws {
        let keys = Set(paths.map(NoteAccess.key))
        try await forgetSaved { keys.contains(NoteAccess.key($0)) }
    }

    /// Forgets the versions of notes that were locked since (the plain file is gone, the locked one is there).
    func forgetVersionsOfLockedNotes(in root: URL) async {
        try? await forgetSaved { path in
            guard !path.lowercased().hasSuffix(Vault.lockedSuffix) else { return false }
            return FileManager.default.fileExists(atPath: root.appendingPathComponent(path + Vault.lockedSuffix).path)
        }
    }

    private func forgetSaved(where matches: @Sendable (String) -> Bool) async throws {
        await PendingRecords.shared.drain(history)  // a save that closed an editor just now is in the history first
        var doomed: Set<String> = []
        for path in try await history.paths() where matches(path) {
            doomed.formUnion(try await history.versions(of: path).filter { $0.reason == .saved }.map(\.id))
        }
        _ = try await history.forget(versionIDs: doomed)  // also when empty: it removes blobs no version refers to
    }
}

/// The writes to a history that were handed over and have not ended, by the identity of the history.
private final class PendingRecords: @unchecked Sendable {
    static let shared = PendingRecords()
    private let lock = NSLock()
    private var tasks: [ObjectIdentifier: [UUID: Task<Void, Never>]] = [:]

    func start(for history: StoredVersionHistory, _ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let (key, id) = (ObjectIdentifier(history), UUID())
        return lock.withLock {
            let task = Task.detached(priority: .utility) { [self] in
                await work()
                lock.withLock { _ = tasks[key]?.removeValue(forKey: id) }
            }
            tasks[key, default: [:]][id] = task
            return task
        }
    }

    func drain(_ history: StoredVersionHistory) async {
        while true {
            let pending = lock.withLock { Array(tasks[ObjectIdentifier(history)]?.values ?? [:].values) }
            if pending.isEmpty { return }
            for task in pending { await task.value }
        }
    }
}

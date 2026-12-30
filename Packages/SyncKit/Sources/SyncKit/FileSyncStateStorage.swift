import Foundation
import VaultKit

/// ``SyncStateStorage`` in a folder outside the vault (`Application Support/Note62/<vaultID>/sync/`):
/// `state.json` (see ``SyncState``) and `base/<hash>` with the content of base versions.
public struct FileSyncStateStorage: SyncStateStorage {
    private let directory: URL
    /// The folder that is synchronized with this state; `nil`: nobody asks whose state it is.
    private let folder: SyncedFolder?

    /// - Parameter vault: the open vault the state is for. A state of another folder with the same vault ID is not
    ///   used for it (``SyncedFolder``).
    public init(directory: URL, vault: Vault? = nil) {
        self.init(directory: directory, folder: vault.map { SyncedFolder(vault: $0) })
    }

    init(directory: URL, folder: SyncedFolder?) {
        self.directory = directory
        self.folder = folder
    }

    /// ``folder`` with the number the folder of the state has now.
    private var currentFolder: SyncedFolder? {
        guard var folder else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(atPath: directory.path)
        folder.stateNumber = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        return folder
    }

    private var stateURL: URL { directory.appendingPathComponent("state.json") }
    private var baseDirectory: URL { directory.appendingPathComponent("base", isDirectory: true) }

    public func loadState() async throws -> SyncState? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        let state = try JSONDecoder().decode(SyncState.self, from: data)
        // A state of a newer version is the engine's to refuse.
        guard state.formatVersion <= SyncState.currentFormatVersion, let saved = state.folder, let now = currentFolder
        else { return state }
        guard saved.isSame(as: now) else { throw SyncStateOfAnotherFolder() }
        return state
    }

    public func saveState(_ state: SyncState) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var state = state
        if let now = currentFolder { state.folder = now }
        try encoder.encode(state).write(to: stateURL, options: .atomic)
    }

    public func baseContent(hash: String) async throws -> Data? {
        guard Self.isHash(hash) else { return nil }
        return try? Data(contentsOf: baseDirectory.appendingPathComponent(hash))
    }

    public func baseContentSize(hash: String) async throws -> Int? {
        guard Self.isHash(hash) else { return nil }
        let attributes = try? FileManager.default.attributesOfItem(
            atPath: baseDirectory.appendingPathComponent(hash).path)
        return (attributes?[.size] as? NSNumber)?.intValue
    }

    public func saveBaseContent(_ data: Data, hash: String) async throws {
        guard Self.isHash(hash) else { return }
        try FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try data.write(to: baseDirectory.appendingPathComponent(hash), options: .atomic)
    }

    public func pruneBaseContent(keeping hashes: Set<String>) async throws {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: baseDirectory.path)) ?? []
        for name in names where Self.isHash(name) && !hashes.contains(name) {
            try? FileManager.default.removeItem(at: baseDirectory.appendingPathComponent(name))
        }
    }

    private static func isHash(_ name: String) -> Bool {
        name.count == 64 && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}

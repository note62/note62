import Foundation

/// ``SyncStateStorage`` in a folder outside the vault (`Application Support/Note62/<vaultID>/sync/`):
/// `state.json` (see ``SyncState``) and `base/<hash>` with the content of base versions.
public struct FileSyncStateStorage: SyncStateStorage {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private var stateURL: URL { directory.appendingPathComponent("state.json") }
    private var baseDirectory: URL { directory.appendingPathComponent("base", isDirectory: true) }

    public func loadState() async throws -> SyncState? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        return try JSONDecoder().decode(SyncState.self, from: data)
    }

    public func saveState(_ state: SyncState) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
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

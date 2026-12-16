import Foundation
import VaultKit

/// Where the app keeps the state of a vault that must not travel with it (`docs/01-architektura.md`): under
/// `Application Support/Note62/<vaultID>/`. `history/` is never cleaned like a cache.
public enum VaultSupportFolders {
    public static func root(applicationSupport: URL, vaultID: UUID) -> URL {
        VaultSupportFolder.root(applicationSupport: applicationSupport, vaultID: vaultID)
    }

    /// Version history (``FileVersionHistoryStorage``).
    public static func history(applicationSupport: URL, vaultID: UUID) -> URL {
        root(applicationSupport: applicationSupport, vaultID: vaultID).appendingPathComponent(
            "history", isDirectory: true)
    }

    /// Synchronization state (``FileSyncStateStorage``).
    public static func sync(applicationSupport: URL, vaultID: UUID) -> URL {
        root(applicationSupport: applicationSupport, vaultID: vaultID).appendingPathComponent("sync", isDirectory: true)
    }
}

/// ``VersionHistoryStorage`` in a folder: `index.json` and `blobs/<hash>` (uncompressed for now; compression is
/// a later optimization because Foundation on Linux has no zlib API).
public struct FileVersionHistoryStorage: VersionHistoryStorage {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }
    private var blobsURL: URL { directory.appendingPathComponent("blobs", isDirectory: true) }

    public func loadIndex() async throws -> HistoryIndex? {
        guard FileManager.default.fileExists(atPath: indexURL.path) else { return nil }
        return try JSONDecoder().decode(HistoryIndex.self, from: Data(contentsOf: indexURL))
    }

    public func saveIndex(_ index: HistoryIndex) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(index).write(to: indexURL, options: .atomic)
    }

    public func blob(hash: String) async throws -> Data? {
        guard Self.isHash(hash) else { return nil }
        let url = blobsURL.appendingPathComponent(hash)
        // Only a file that is not there is missing content; a file that cannot be read is an error (never "gone").
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    public func saveBlob(_ data: Data, hash: String) async throws {
        guard Self.isHash(hash) else { return }
        let url = blobsURL.appendingPathComponent(hash)
        if FileManager.default.fileExists(atPath: url.path) { return }  // same hash, same content
        try FileManager.default.createDirectory(at: blobsURL, withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    public func deleteBlob(hash: String) async throws {
        guard Self.isHash(hash) else { return }
        try Self.remove(blobsURL.appendingPathComponent(hash))
    }

    /// Removes a file or folder; one that is not there is fine, any other failure is thrown (readable content that
    /// stays on the disk must not be taken for removed).
    private static func remove(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            if !FileManager.default.fileExists(atPath: url.path) { return }
            throw error
        }
    }

    public func blobHashes() async throws -> Set<String> {
        guard FileManager.default.fileExists(atPath: blobsURL.path) else { return [] }
        return Set(try FileManager.default.contentsOfDirectory(atPath: blobsURL.path).filter(Self.isHash))
    }

    public func deleteEverything() async throws {
        try Self.remove(blobsURL)
        try Self.remove(indexURL)
    }

    private static func isHash(_ name: String) -> Bool {
        name.count == 64 && name.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}

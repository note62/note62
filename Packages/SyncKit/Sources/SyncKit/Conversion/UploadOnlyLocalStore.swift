import Foundation

/// The local files for a run that only reads them (the conversion of a vault to a new place, ``VaultConversion``):
/// everything that would change a local file fails, so a run that wanted to download, merge or delete something (the
/// new place was not empty after all) ends with a failed path instead of touching the vault of the user.
struct UploadOnlyLocalStore: SyncLocalStore {
    struct Refused: Error, Equatable {}

    let base: any SyncLocalStore

    func scan() async throws -> [LocalFileInfo] { try await base.scan() }
    func stat(_ path: String) async throws -> LocalFileInfo? { try await base.stat(path) }
    func read(_ path: String) async throws -> Data { try await base.read(path) }
    func isIgnored(_ path: String) -> Bool { base.isIgnored(path) }
    func requestDownload(_ path: String) async { await base.requestDownload(path) }

    func write(_ data: Data, to path: String, expectedHash: String?) async throws -> Bool { throw Refused() }
    func move(from source: String, to destination: String) async throws { throw Refused() }
    func trash(_ path: String) async throws { throw Refused() }
    func erase(_ path: String) async throws { throw Refused() }
    func keepErasedCopy(_ data: Data, of path: String, at date: Date) async throws { throw Refused() }
    func removeErasedCopies(olderThan cutoff: Date) async throws {}
    func forgetTrashed(_ path: String) async throws -> Int { 0 }
    func holdWriters(_ path: String) async {}
    func releaseWriters(_ path: String) async {}
    func hasTrashed(_ path: String) async -> Bool { false }
}

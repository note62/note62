import Foundation
import SyncKit

/// One ``StoredVersionHistory`` for each history folder, for the whole app. The history keeps its index in memory
/// and writes it whole, so the synchronization and the write tools of the MCP server must use the same instance: two
/// instances on one folder would each save an index that lacks the versions of the other.
final class SharedVersionHistories: @unchecked Sendable {
    private static let shared = SharedVersionHistories()
    private let lock = NSLock()
    private var histories: [String: StoredVersionHistory] = [:]

    /// The history in `directory`; the first caller decides the name of the device the versions are recorded with.
    static func history(directory: URL, deviceName: String) -> StoredVersionHistory {
        shared.lock.withLock {
            let key = directory.standardizedFileURL.path
            if let known = shared.histories[key] { return known }
            let made = StoredVersionHistory(
                storage: FileVersionHistoryStorage(directory: directory), deviceName: deviceName)
            shared.histories[key] = made
            return made
        }
    }

    /// The history of `directory` if one was made; `remove` also takes it out of use (its folder moved, #1008).
    static func existing(directory: URL, remove: Bool = false) -> StoredVersionHistory? {
        shared.lock.withLock {
            let key = directory.standardizedFileURL.path
            return remove ? shared.histories.removeValue(forKey: key) : shared.histories[key]
        }
    }
}

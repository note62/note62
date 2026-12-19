import Foundation
import SyncKit
import VaultKit

/// The versions of a note follow it when the note is moved or renamed, or when a folder with it is (docs/06 "Historie
/// verzí", docs/08). The history is in the folder of the vault in Application Support, the one the synchronization
/// and the write tools of the MCP server share (``SharedVersionHistories``), so it is the same for a vault with and
/// without synchronization.
enum HistoryMoves {
    /// The new path of a path after `moves` (all of them happen at once, the first that fits decides); `nil` when it
    /// stays. A locked note keeps its versions under the path with the suffix of a locked file, so that one follows too.
    static func newPath(after moves: [(from: String, to: String)]) -> @Sendable (String) -> String? {
        // The locked counterpart is exactly that file, never a subtree: a folder `Docs.n62lock` is an ordinary folder
        // next to `Docs` and does not move with it.
        let locked = moves.map { (from: $0.from + Vault.lockedSuffix, to: $0.to + Vault.lockedSuffix) }
        return { path in
            for pair in moves where VaultPath.isDescendant(path, of: pair.from) {
                let rest = VaultPath.components(path).dropFirst(VaultPath.components(pair.from).count)
                return ([pair.to] + rest).joined(separator: "/")
            }
            for pair in locked where VaultPath.isDescendant(path, of: pair.from) {
                guard VaultPath.components(path).count == VaultPath.components(pair.from).count else { continue }
                return pair.to
            }
            return nil
        }
    }

    static func apply(_ moves: [(from: String, to: String)], to history: StoredVersionHistory) async {
        guard !moves.isEmpty else { return }
        await SaveVersionRecorder.drain(history)  // a save on its way would land under the old path
        _ = try? await history.movePaths(newPath(after: moves))
    }
}

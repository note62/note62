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
        let pairs = moves.flatMap { move in
            [(move.from, move.to), (move.from + Vault.lockedSuffix, move.to + Vault.lockedSuffix)]
        }
        return { path in
            for pair in pairs where VaultPath.isDescendant(path, of: pair.0) {
                let rest = VaultPath.components(path).dropFirst(VaultPath.components(pair.0).count)
                return ([pair.1] + rest).joined(separator: "/")
            }
            return nil
        }
    }

    static func apply(_ moves: [(from: String, to: String)], to history: StoredVersionHistory) async {
        guard !moves.isEmpty else { return }
        _ = try? await history.movePaths(newPath(after: moves))
    }
}

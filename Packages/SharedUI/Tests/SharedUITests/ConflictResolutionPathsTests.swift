import Foundation
import SyncKit
import Testing

@testable import SharedUI

/// Every file a resolution discards or replaces is saved (or refused) before it, in each choice and for both
/// ownerships of a lock conflict, and for an ordinary one.
@Suite struct ConflictResolutionPathsTests {
    private func row(lock: Bool, mineIsCopy: Bool) -> ConflictRow {
        ConflictRow(
            id: "c", path: "Secret (konflikt).md.n62lock", copyPath: "Secret.md.n62lock", name: "Secret.md.n62lock",
            folder: "", device: "Mac", createdAt: Date(timeIntervalSince1970: 0), isLocked: lock, resolution: nil,
            resolvedAt: nil, mineIsCopy: mineIsCopy, isLockConflict: lock)
    }

    /// What the engine discards or replaces (`SyncEngine.resolveOrdinary` and `resolveLockConflict`).
    private func changed(_ choice: ConflictChoice, _ row: ConflictRow) -> Set<String> {
        if row.isLockConflict {
            switch choice {
            case .keepBoth: return []
            case .keepMine: return row.mineIsCopy ? [row.path] : []
            case .keepRemote: return row.mineIsCopy ? [] : [row.path]
            }
        }
        switch choice {
        case .keepBoth: return []
        case .keepMine: return [row.copyPath]
        case .keepRemote: return [row.path, row.copyPath]
        }
    }

    @Test func theSavedPathsCoverEverythingTheResolutionChanges() {
        for lock in [false, true] {
            for mineIsCopy in [false, true] {
                let row = row(lock: lock, mineIsCopy: mineIsCopy)
                for choice in [ConflictChoice.keepMine, .keepRemote, .keepBoth] {
                    let saved = Set(ConflictsModel.pathsToSave(for: choice, in: row))
                    #expect(
                        changed(choice, row).isSubset(of: saved),
                        "\(choice) lock=\(lock) mineIsCopy=\(mineIsCopy)")
                }
            }
        }
    }

    @Test func keepingMineOfALockStartedHereSavesTheEditThatIsDiscarded() {
        let row = row(lock: true, mineIsCopy: true)
        #expect(ConflictsModel.pathsToSave(for: .keepMine, in: row).contains(row.path))
    }
}

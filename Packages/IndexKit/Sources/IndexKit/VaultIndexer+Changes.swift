import Foundation
import GRDB
import VaultKit

extension VaultIndexer {
    /// Writes one note inside a savepoint. A note the database refuses (a constraint, a value that is too big) is
    /// recorded as a problem of its file and the rest of the batch goes on; a failure of the database as such
    /// (full disk, damaged file, busy) still stops the run.
    static func applyIsolated(
        _ write: NoteWrite, item: DiskItem, db: Database, now: Double, state: inout WriteState
    ) throws {
        var local = WriteState()
        do {
            try db.inSavepoint {
                try IndexWriter.apply(write, db: db, now: now, state: &local)
                return .commit
            }
        } catch let error as DatabaseError where error.isPerRowFailure {
            local = WriteState()
            let problem = NoteWrite(
                kind: .problem(
                    path: item.path, kind: .unreadable, message: error.description, mtime: item.mtime,
                    size: item.size),
                forceUID: nil, hints: [:])
            try db.inSavepoint {
                try IndexWriter.apply(problem, db: db, now: now, state: &local)
                return .commit
            }
        }
        state.affectedKeys.formUnion(local.affectedKeys)
        state.newLinkIDs += local.newLinkIDs
        state.report.added += local.report.added
        state.report.updated += local.report.updated
        state.report.moved += local.report.moved
        state.report.removed += local.report.removed
        state.report.problems += local.report.problems
        state.report.attachmentsChanged += local.report.attachmentsChanged
        state.report.attachmentTextRemoved += local.report.attachmentTextRemoved
    }
}

extension DatabaseError {
    /// The failure belongs to the data of one note, not to the database.
    fileprivate var isPerRowFailure: Bool {
        switch resultCode.primaryResultCode {
        case .SQLITE_CONSTRAINT, .SQLITE_TOOBIG, .SQLITE_MISMATCH, .SQLITE_RANGE, .SQLITE_ERROR: true
        default: false
        }
    }
}

/// Batches of changes waiting for the indexer. `next()` gives everything that is waiting as one list.
actor ChangeQueue {
    private var pending: [VaultChange] = []
    private var finished = false
    private var waiting: CheckedContinuation<Void, Never>?

    var isEmpty: Bool { pending.isEmpty }

    func add(_ batch: [VaultChange]) {
        pending += batch
        waiting?.resume()
        waiting = nil
    }

    func finish() {
        finished = true
        waiting?.resume()
        waiting = nil
    }

    /// Nil when the stream ended and nothing is left.
    func next() async -> [VaultChange]? {
        while pending.isEmpty {
            if finished || Task.isCancelled { return nil }
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiting = $0 }
            } onCancel: {
                Task { await self.finish() }
            }
        }
        let batch = pending
        pending = []
        return batch
    }
}

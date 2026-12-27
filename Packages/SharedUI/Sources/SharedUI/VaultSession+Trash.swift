import Foundation
import SyncKit
import VaultKit

// The trash of the vault (`.trash/`): emptying what is older than the retention, and the browser model. The move to
// the trash and its undo are in `VaultSession+Items.swift`.

/// Remembers when the trash of a vault was emptied last, so that it happens at most once a day.
@MainActor
public protocol TrashSweepStore: AnyObject {
    func load(vault: UUID) -> Date?
    func save(_ date: Date, vault: UUID)
}

/// Keeps the moment in `UserDefaults`, one per vault. The trash belongs to the device, so does this.
@MainActor
public final class UserDefaultsTrashSweepStore: TrashSweepStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load(vault: UUID) -> Date? {
        defaults.object(forKey: key(vault)) as? Date
    }

    public func save(_ date: Date, vault: UUID) {
        defaults.set(date, forKey: key(vault))
    }

    private func key(_ vault: UUID) -> String { "trash.swept.\(vault.uuidString)" }
}

extension VaultSession {
    /// The shortest time between two emptyings of the trash.
    static let trashSweepInterval: TimeInterval = 86400

    /// The longest time past the last emptying after which the clock is still believed (60 days).
    static let trashSweepMaximumGap: TimeInterval = 60 * 86400

    /// Starts the emptying of the old items of the trash; it runs off the main thread after the vault was opened.
    func startTrashSweep() {
        guard trashSweepStore != nil else { return }
        items.sweepTask?.cancel()
        items.sweepTask = Task { [weak self] in await self?.sweepTrashIfDue() }
    }

    /// Empties what has been in the trash for more than 30 days, unless that happened less than a day ago (the
    /// clock is ``now``). Returns the number of items removed, or `nil` when nothing was due or the trash could not
    /// be emptied (the next opening tries again).
    ///
    /// When the clock is more than ``trashSweepMaximumGap`` (60 days) past the last successful emptying, this run
    /// deletes nothing and only notes the time: a clock that jumped forward must not empty the whole trash, and a
    /// vault that was really not opened for two months is emptied by the next run, a day later.
    @discardableResult
    func sweepTrashIfDue() async -> Int? {
        guard let store = trashSweepStore else { return nil }
        let moment = now()
        let last = store.load(vault: vault.id)
        if let last {
            let elapsed = moment.timeIntervalSince(last)
            if elapsed >= 0 && elapsed < Self.trashSweepInterval { return nil }
            if elapsed > Self.trashSweepMaximumGap {
                store.save(moment, vault: vault.id)
                return nil
            }
        }
        let vault = vault
        let flag = CancelFlag()
        let removed = try? await withTaskCancellationHandler {
            try await OffMain.job {
                try VaultTrash(vault: vault).emptyExpired(now: moment, shouldContinue: { !flag.isCancelled })
            }.value
        } onCancel: {
            flag.cancel()
        }
        guard let removed, !Task.isCancelled else { return nil }
        store.save(moment, vault: vault.id)
        return removed
    }

    /// The model of the trash browser. A restored file shows up in the tree at once, and the bar of the undo goes
    /// when what it would take back is not in the trash any more.
    public func makeTrashModel() -> TrashModel {
        TrashModel(vault: vault, now: now) { [weak self] restored, gone in
            guard let self, !self.isStopped else { return }
            await self.reload()
            await self.handle(
                restored.flatMap { [VaultChange.changed($0), .subtreeChanged(VaultPath.parent(of: $0))] })
            // A note that came back into a folder protected meanwhile is plain text: lock it like a moved note.
            let autoLock = await self.lockMovedNotes(restored.map { (from: "", to: $0) })
            if !autoLock.failed.isEmpty { self.unprotectedMovedNotes = autoLock.failed }
            self.dismissUndoWhenGone(touching: gone)
        }
    }

    /// The bar of the undo goes when what it would take back is gone, or when the browser took something out of
    /// the trashed folder it would restore (the undo would then find the folder in the way).
    private func dismissUndoWhenGone(touching gone: [String]) {
        guard let trashed = items.lastTrashed else { return }
        for item in [trashed] + trashed.others {
            let touched = gone.contains { $0 == item.trashPath || VaultPath.isDescendant($0, of: item.trashPath) }
            var info = stat()
            if touched || lstat(vault.rootURL.path + "/" + item.trashPath, &info) != 0 {
                dismissLastTrashed()
                return
            }
        }
    }
}

/// Tells the emptying that runs off the main thread that the window was closed.
final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() { lock.withLock { cancelled = true } }
}

/// The identity of a file or folder of the trash on its disk.
struct TrashedFile: Equatable, Sendable {
    private let device: UInt64
    private let inode: UInt64

    init?(at trashPath: String, in vault: Vault) {
        var info = stat()
        guard lstat(vault.rootURL.path + "/" + trashPath, &info) == 0 else { return nil }
        device = UInt64(truncatingIfNeeded: info.st_dev)
        inode = UInt64(info.st_ino)
    }
}

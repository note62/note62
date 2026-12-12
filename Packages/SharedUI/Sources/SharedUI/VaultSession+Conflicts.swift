import Foundation
import LockKit
import SyncKit

extension VaultSession {
    /// The model of the conflict window of this vault; `nil` when the app has no synchronization.
    ///
    /// The open note is changed only through the editor: the model asks for its unsaved changes to be written
    /// (``OpenNote/flushNow()``) before a resolution replaces the file, and the file that the engine writes reaches
    /// the editor like any change from outside (``OpenNote/diskDidChange(_:)``).
    public func makeConflictsModel() -> ConflictsModel? {
        guard let sync else { return nil }
        let environment = ConflictEnvironment(
            isLocked: { [weak self] path in self?.isLockedPath(path) ?? false },
            decrypt: { [weak self] in
                guard let session = self?.locks.currentSession else { return nil }
                return { data in try session.decrypt(data) }
            },
            noteState: { [weak self] path in
                guard let open = self?.openNote, open.path == path else { return .closed }
                if open.conflict != nil { return .blocked }
                return open.isDirty ? .dirty : .clean
            },
            saveNote: { [weak self] path in
                guard let open = self?.openNote, open.path == path else { return true }
                open.flushNow()
                return !open.isDirty
            },
            modified: { [weak self] path in
                guard let root = self?.vault.rootURL else { return nil }
                let url = root.appendingPathComponent(path)
                return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            })
        return ConflictsModel(
            engine: { try await sync.conflictEngine() }, environment: environment,
            didChange: { [weak sync] count in sync?.conflictsDidChange(open: count) })
    }
}

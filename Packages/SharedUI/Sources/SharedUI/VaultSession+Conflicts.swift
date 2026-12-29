import Foundation
import LockKit
import Observation
import SyncKit
import VaultKit

/// Runs the actions of the conflict window as actions of the service of the vault: one after another and never next
/// to a synchronization (``SyncService/withConflictEngine(_:)``).
private struct ServiceConflictAccess: ConflictEngineAccess {
    let service: SyncService

    func withEngine<T: Sendable>(_ body: @Sendable (SyncEngine) async throws -> T) async throws -> T {
        try await service.withConflictEngine(body)
    }
}

extension ConflictEnvironment {
    /// Decrypts the versions of the file at `paths` (the file and its copy); `nil` while they are locked.
    func decryptor(for paths: [String]) -> (@Sendable (Data) throws -> Data)? {
        guard paths.allSatisfy(stillOpen), let decrypt = decrypt() else { return nil }
        let stillOpen = stillOpen
        return { data in
            guard paths.allSatisfy(stillOpen) else { throw LockError.io("the journal is closed") }
            return try decrypt(data)
        }
    }
}

extension VaultSession {
    /// The model of the conflict window of this vault; `nil` when the app has no synchronization.
    ///
    /// The open note is changed only through the editor: the model asks for its unsaved changes to be written
    /// (``OpenNote/flushNow()``) before a resolution replaces the file, and the file that the engine writes reaches
    /// the editor like any change from outside (``OpenNote/diskDidChange(_:)``). The model follows the lock of the
    /// vault: when it is locked, what was decrypted for the window is dropped (docs/16).
    public func makeConflictsModel() -> ConflictsModel? {
        guard let sync else { return nil }
        let environment = conflictEnvironment()
        let model = ConflictsModel(
            access: ServiceConflictAccess(service: sync), environment: environment,
            didChange: { [weak sync] count in sync?.conflictsDidChange(open: count) })
        Self.followLock(
            of: locks, isAlive: { [weak model] in model != nil },
            react: { [weak model] in await model?.vaultLockDidChange() })
        return model
    }

    /// What the conflict model needs from the vault: the lock, the keys, the editors, the files.
    func conflictEnvironment() -> ConflictEnvironment {
        let root = vault.rootURL
        let id = vault.id
        var environment = ConflictEnvironment(
            // By the name alone, so that it stays true (safe) whatever happens to the session.
            isLocked: { path in LockedNoteName.holdsLockedText(VaultPath.name(of: path)) },
            decrypt: { [weak self] in
                guard let holder = self?.locks.sessionHolder, holder.current != nil else { return nil }
                // Asks the holder at the time of use: a closure kept past `lock()` decrypts nothing.
                return { data in
                    guard let session = holder.current else { throw LockError.io("the notes are locked") }
                    return try session.decrypt(data)
                }
            },
            noteState: { [id] path in
                let editors = VaultSession.editors(ofVault: id, at: path)
                guard !editors.isEmpty else { return .closed }
                if editors.contains(where: { $0.conflict != nil }) { return .blocked }
                return editors.contains(where: \.isDirty) ? .dirty : .clean
            },
            saveNote: { [id] path in
                let editors = VaultSession.editors(ofVault: id, at: path)
                for editor in editors { editor.flushNow() }
                return editors.allSatisfy { !$0.isDirty }
            },
            fileInfo: { path in
                let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
                guard let values = try? root.appendingPathComponent(path).resourceValues(forKeys: keys),
                    let size = values.fileSize
                else { return nil }
                return ConflictFileInfo(size: Int64(size), modified: values.contentModificationDate)
            })
        environment.stillOpen = { [vault] in !vault.isInClosedJournal($0) }
        return environment
    }

    /// The editors of the note at `path` in every window of the vault: the open ones and those that were closed with
    /// a failed write and still try to save (`unsavedClosedNotes`). Each of them can overwrite the file when it
    /// finally succeeds, whichever window it belongs to.
    static func editors(ofVault id: UUID, at path: String) -> [OpenNote] {
        let key = VaultPath.normalized(path)
        liveSessions[id] = liveSessions[id]?.filter { $0.session != nil }
        return (liveSessions[id] ?? []).compactMap(\.session).filter { !$0.isStopped }.flatMap { session in
            ([session.openNote] + session.unsavedClosedNotes.map(Optional.some)).compactMap { $0 }
        }.filter { VaultPath.normalized($0.path) == key }
    }

    /// The sessions that are open on a vault (by the id of the vault); a session is added when it is made and
    /// dropped when it is gone.
    private static var liveSessions: [UUID: [WeakSession]] = [:]

    /// The other windows that have this vault open (live sessions on the same folder).
    func siblingSessions() -> [VaultSession] {
        let root = vault.rootURL.standardizedFileURL
        Self.liveSessions[vault.id] = Self.liveSessions[vault.id]?.filter { $0.session != nil }
        return (Self.liveSessions[vault.id] ?? []).compactMap(\.session).filter {
            $0 !== self && !$0.isStopped && $0.vault.rootURL.standardizedFileURL == root
        }
    }

    func registerAsLive() {
        Self.liveSessions[vault.id, default: []].append(WeakSession(self))
    }

    private struct WeakSession {
        weak var session: VaultSession?
        init(_ session: VaultSession) { self.session = session }
    }

    /// Calls `react` whenever the vault is locked or unlocked, or a journal opens or closes, for as long as `isAlive` says so. The observation is
    /// registered again before `react` runs, so there is no moment (while `react` is busy) in which a change of the
    /// lock goes unnoticed.
    static func followLock(
        of locks: VaultLockModel, isAlive: @escaping @MainActor () -> Bool,
        react: @escaping @MainActor () async -> Void
    ) {
        withObservationTracking {
            _ = locks.state
            _ = locks.journalRevision
        } onChange: { [weak locks] in
            // The change is reported before it is made: this runs after the current turn has ended.
            Task { @MainActor in
                guard let locks, isAlive() else { return }
                followLock(of: locks, isAlive: isAlive, react: react)
                await react()
            }
        }
    }
}

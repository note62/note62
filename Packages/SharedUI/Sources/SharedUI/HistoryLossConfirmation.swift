import Foundation
import LockKit
import VaultKit

/// What the person decides when a saved conversation that holds the text of a note cannot be encrypted (docs/16).
public enum HistoryLossChoice: Equatable, Sendable {
    /// The conversations that cannot be encrypted are deleted, and the notes are protected.
    case deleteAndProtect
    /// Nothing is deleted and the notes are not protected.
    case cancel
}

/// What a window of the agent panel does for notes that are about to be protected.
public enum HistoryProtectionStep: Equatable, Sendable {
    /// Encrypts what can be encrypted and deletes nothing; returns how many conversations it left because it could not
    /// encrypt them. Registers nothing: while the person is asked, no window may take the notes for protected (and
    /// delete a conversation for them on its next save).
    case probe
    /// The protection goes on: encrypts what holds the text of the notes, registers them as protected for the other
    /// windows and, with `mayDelete`, deletes what cannot be encrypted.
    case commit(mayDelete: Bool)
    /// Takes the registration of `commit` back.
    case retract
}

extension VaultSession {
    /// Runs `handler` with the paths of the notes that are about to be protected with a password and the step to take.
    /// Returns the function that removes the observer.
    public func observeGuardedProtection(
        _ handler: @escaping @MainActor ([String], HistoryProtectionStep) -> Int
    ) -> () -> Void {
        let id = UUID()
        observers.guarded[id] = handler
        return { [weak self] in self?.observers.guarded[id] = nil }
    }

    /// Asked, with the number of conversations, before a conversation of the agent that cannot be encrypted is deleted
    /// to protect a note. Without it (or when it answers `.cancel`) the note is not protected and nothing is deleted.
    public var confirmHistoryLoss: (@MainActor (Int) async -> HistoryLossChoice)? {
        get { observers.confirmHistoryLoss }
        set { observers.confirmHistoryLoss = newValue }
    }

    /// Encrypts what holds the text of `paths` outside the vault. Conversations that cannot be encrypted are never
    /// deleted without the person's consent: they are counted, the person is asked, and only `.deleteAndProtect`
    /// deletes them. Throws `NoteLockFailure.cancelled` otherwise (what was encrypted stays encrypted, nothing is lost).
    func protectHistory(of paths: [String]) async throws {
        try await protectConversations(of: paths)
        // What the app keeps for the agent outside the vault: when it cannot be removed, the notes are not locked.
        for step in observers.steps.values {
            do { try await step(paths) } catch {
                // The locking does not happen: the protection of the conversations registered above is taken back.
                for observer in observers.guarded.values { _ = observer(paths, .retract) }
                throw NoteLockFailure.failed("the version history of the agent cannot be cleaned")
            }
        }
    }

    private func protectConversations(of paths: [String]) async throws {
        let observers = { Array(self.observers.guarded.values) }
        var unsealable = observers().reduce(0) { $0 + $1(paths, .probe) }
        if unsealable == 0 {
            // Nothing to ask: the protection is registered. Should something new fail now, it is taken back before the
            // person is asked (nothing is registered while they decide).
            unsealable = observers().reduce(0) { $0 + $1(paths, .commit(mayDelete: false)) }
            if unsealable > 0 { for observer in observers() { _ = observer(paths, .retract) } }
        }
        guard unsealable > 0 else { return }
        guard let confirm = self.observers.confirmHistoryLoss, await confirm(unsealable) == .deleteAndProtect else {
            throw NoteLockFailure.cancelled
        }
        for observer in observers() { _ = observer(paths, .commit(mayDelete: true)) }
    }
}

extension VaultSession {
    /// `protectHistory(of:)` for a note that was open and is closed: it is shown again when the person cancels.
    func protectHistory(of paths: [String], reopening reopened: String?) async throws {
        do { try await protectHistory(of: paths) } catch {
            if let reopened { startOpening(reopened, continuing: true) }
            throw error
        }
    }

    /// Marks the folder and locks its notes. The conversations that cannot be encrypted are asked about before the
    /// mark exists: with the mark the panel would take the folder for protected and delete them without asking.
    func markAndLock(
        folder path: String, notes: [String], shared: SharedAttachmentChoice = .copy
    ) async throws -> FolderLockResult {
        try await protectHistory(of: notes)
        let storage = LockedFolderStorage(vaultRoot: vault.rootURL)
        let wasMarked = storage.paths().contains(path)
        // The mark first: from now on a new note in the folder is locked, even when the folder was empty.
        do { try storage.mark(path) } catch { throw NoteLockFailure.failed("the folder cannot be marked as locked") }
        refreshLockedFolders()
        do {
            let files = AttachmentProtection.readableFiles(in: path, of: root)
            return try await lockNotes(at: notes, shared: shared, files: files)
        } catch NoteLockFailure.cancelled {
            // Nothing is changed: the mark added above goes again (one that was there before stays).
            if !wasMarked { try? storage.unmark(path) }
            refreshLockedFolders()
            throw NoteLockFailure.cancelled
        }
    }
}

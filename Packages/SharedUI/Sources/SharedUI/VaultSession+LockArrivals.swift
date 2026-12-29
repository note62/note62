import Foundation
import LockKit
import VaultKit

// What arrives in a protected folder by a move or from the trash is encrypted at once (docs/16).

extension VaultSession {
    /// Notes and files moved into a locked folder get locked (they were moved as they are, so they are still plain).
    /// Returns how many were encrypted and the ones that stay readable (the person is told): those that could not be
    /// encrypted and the files that notes outside the folder use.
    func lockMovedNotes(_ moves: [(from: String, to: String)]) async -> (locked: Int, failed: [String]) {
        refreshLockedFolders()
        guard !lockedFolders.isEmpty else { return (0, []) }
        var notes: [String] = []
        var files: [String] = []
        for move in moves {
            guard let item = root.item(at: move.to) else { continue }
            if item.isFolder {
                notes += AttachmentProtection.notes(in: item, where: { !$0.isLocked }).map(\.id)
                files += AttachmentProtection.readableFiles(in: move.to, of: root)
            } else if item.kind == .note, !item.isLocked {
                notes.append(move.to)
            } else if item.isAttachment, !item.isProtectedAttachment {
                files.append(move.to)
            }
        }
        notes = notes.filter { isInLockedFolder(VaultPath.parent(of: $0)) }
        files = files.filter { isInLockedFolder(VaultPath.parent(of: $0)) }
        guard !notes.isEmpty || !files.isEmpty else { return (0, []) }
        do {
            let result = try await lockNotes(at: notes, lockSession: false, files: files)
            let arrived = Set(files)
            let readable = Set(result.attachments.keptReadable + result.attachments.issues.map(\.path))
            let encrypted = result.attachments.protected.filter { protected in
                files.contains { protected == LockedAttachment.protectedName(for: $0) }
            }
            return (
                result.succeeded.count + encrypted.count,
                result.failures.map(\.path) + readable.filter(arrived.contains).sorted()
            )
        } catch {
            return (0, notes + files)
        }
    }
}

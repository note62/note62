import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension Vault {
    /// Moves a file or a folder back out of `.trash/` (the way back of ``moveToTrash(_:)``): `trashPath` is the
    /// path below the vault root as ``moveToTrash(_:)`` returned it (`.trash/Notes/a.md`), `destination` the
    /// vault path it comes to (usually where it was). Missing parent folders of the destination are created.
    ///
    /// Like ``move(from:to:)`` this is one atomic rename that never replaces: when something is at the destination
    /// (also one that appeared a moment ago), it fails with ``VaultError/alreadyExists(_:)`` and the item stays in
    /// the trash. There is no window between a check of the destination and the move.
    ///
    /// The journals the item belongs to, or has in it, are journals again (`TrashedJournals.swift`). When an ordinary
    /// folder has the name of such a journal, that folder is what ``VaultError/alreadyExists(_:)`` names.
    ///
    /// - Parameter roles: the roles (journal, inbox, ...) that the folder, or folders below it, had before the trash
    ///   took them away, with their paths *as they are after the restore*. A role comes back only when it has no
    ///   folder now, is not switched off and the folder has no other role: nobody's later choice is overridden.
    ///   Failing to write the roles is not an error of the restore (the move has happened).
    /// - Throws: ``VaultError/invalidPath(_:)`` when `trashPath` is not inside `.trash/` or the destination cannot be
    ///   used (the trash and `.note62/` are not destinations), ``VaultError/notFound(_:)``,
    ///   ``VaultError/alreadyExists(_:)``, ``VaultError/symbolicLink(_:)``.
    public func restoreFromTrash(
        _ trashPath: String, to destination: String, roles: [FolderRole: String] = [:]
    ) throws {
        let sourceParts = try VaultPath.validatedComponents(trashPath)
        guard sourceParts.count >= 2, VaultPath.folded(sourceParts[0]) == Self.trashFolderName,
            !TrashLedger.isReserved(sourceParts[1])
        else {
            throw VaultError.invalidPath(trashPath)
        }
        let destinationParts = try VaultPath.validatedComponents(destination)
        // The locks come first and nothing of the file system is looked at before them: the folder of the item
        // may leave the trash while this waits (another restore, an emptying), and a descriptor opened before
        // would then point into the live vault. The rename and the roles are one step under the lock of the roles,
        // like in ``move(from:to:)``: a concurrent move of the restored folder cannot leave a role on a path that
        // is already gone. The lock of the trash is held over the rename and the forgetting of the record, so an
        // emptying (which holds descriptors of what it is about to delete) never sees the item leave in between; if
        // the lock cannot be taken the restore is refused, not risked.
        try serializingFolderRoles(requireLock: false) { locked in
            try withTrashLock { held in
                guard held else { throw VaultError.io(path: trashPath, message: "The trash is in use.") }
                // The destination is checked like the one of a move: not `.trash` or `.note62`, no link on the
                // way; a link in the last place is an occupied name.
                _ = try resolve(destination, allowTrash: false, finalMayBeLink: true)
                let fromDirectory = try openDirectory(Array(sourceParts.dropLast()), create: false, path: trashPath)
                defer { close(fromDirectory) }
                let from = AtomicMove.Location(directory: fromDirectory, name: sourceParts[sourceParts.count - 1])
                var sourceInfo = stat()
                guard fstatat(from.directory, from.name, &sourceInfo, AT_SYMLINK_NOFOLLOW) == 0 else {
                    throw VaultError.notFound(trashPath)
                }
                let isFolder = sourceInfo.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
                try returningJournals(trashPath, to: destination, isFolder: isFolder) {
                    let toDirectory = try openDirectory(
                        Array(destinationParts.dropLast()), create: true, path: destination)
                    defer { close(toDirectory) }
                    let name = destinationParts[destinationParts.count - 1]
                    do {
                        try AtomicMove.renameWithoutReplacing(
                            from: from, to: AtomicMove.Location(directory: toDirectory, name: name),
                            isDirectory: isFolder, lockPath: moveLockPath)
                    } catch let failure as POSIXFailure {
                        throw mapMoveFailure(failure, source: trashPath, destination: destination)
                    }
                    // What was restored is not in the trash any more: its moment must not meet a later item at the
                    // same path.
                    noteForgotten([trashPath])
                }
            }
            if locked && !roles.isEmpty { giveBackFolderRoles(roles) }
        }
    }

    private func giveBackFolderRoles(_ roles: [FolderRole: String]) {
        try? applyFolderRoleChange { current in
            for role in FolderRole.allCases {
                guard let path = roles[role], current[role] == nil, !current.isUnused(role),
                    current.role(of: path) == nil
                else { continue }
                try? current.set(role, to: actualSpelling(of: path))
            }
        }
    }
}

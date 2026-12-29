import Foundation
import LockKit
import VaultKit

/// What was found out about the marks of the protected folders last.
struct ProtectionReading {
    /// A mark cannot be read and it is not known which folder it is of.
    var isUnclear = false
    var marks = FolderProtection.Marks()
    /// It was said that what was shared waits until the marks can be read.
    var saidThatSharesWait = false
    /// The shared items that wait because their folder is protected, and it was said.
    var sharesSaidToWait: Set<String> = []
}

/// The marks of the protected folders that are not here or cannot be read (docs/16): until they can, nothing readable
/// is written into a folder they could belong to.
extension VaultSession {
    /// A mark of a protected folder cannot be read and it is not known which folder it is of: until it can, nothing
    /// readable is written into any folder.
    public var isProtectionUnclear: Bool { protection.isUnclear }

    /// Like ``keyForNewNote(in:)``, and says it when the note cannot be written because the marks cannot be read.
    func keyToCreate(in folder: String) -> LockPublicKey?? {
        let key = keyForNewNote(in: folder)
        if key == nil { reportUnclearProtection(of: folder) }
        return key
    }

    /// Whether files may be written into `folder` as far as the marks tell; says it when not.
    func mayWriteFiles(into folder: String) -> Bool {
        refreshLockedFolders()
        guard isProtectionUnclear(of: folder) else { return true }
        attachmentFailure = AttachmentFailure(name: nil, message: Self.unclearProtectionMessage)
        return false
    }

    /// Reads the marks of the locked folders again (another device or `n62` may have changed them).
    func refreshLockedFolders() {
        let reader = FolderProtection(vault: vault)
        let marks = reader.marks()
        let resolved = marks.resolved(among: marks.isComplete ? [] : allFolders + lockedFolders)
        if resolved.folders != lockedFolders {
            lockedFolders = resolved.folders
            sealKeptEntries()
        }
        if resolved.isUnclear != protection.isUnclear { protection.isUnclear = resolved.isUnclear }
        guard marks != protection.marks else { return }
        protection.marks = marks
        reader.requestDownload(of: marks)
    }

    /// Whether it cannot be told if `folder` is protected. Nothing readable is written there then, and nothing
    /// encrypted either: the folder may be an ordinary one. The top of the vault is never protected.
    func isProtectionUnclear(of folder: String) -> Bool {
        isProtectionUnclear && !VaultPath.components(folder).isEmpty && !isInLockedFolder(folder)
    }

    nonisolated static var unclearProtectionMessage: String {
        String(
            localized:
                "It is not known yet which folders are protected, so nothing was written. Try again in a moment.")
    }

    /// Says that nothing was written into `folder` because of ``isProtectionUnclear(of:)``; `false` when it is clear.
    @discardableResult
    func reportUnclearProtection(of folder: String) -> Bool {
        guard isProtectionUnclear(of: folder) else { return false }
        writeRefusal = Self.unclearProtectionMessage
        return true
    }

    /// Removes the marks of the folder and of the folders below it, also those that cannot be read.
    func removeProtectionMarks(of path: String) throws {
        let reader = FolderProtection(vault: vault)
        for folder in markedFolders where VaultPath.isDescendant(folder, of: path) {
            try reader.removeUnread(folder)
        }
        try LockedFolderStorage(vaultRoot: vault.rootURL).unmark(path)
    }
}

/// How a file that belongs to a note is written.
enum FileProtection: Equatable {
    case readable
    case encrypted
    /// It cannot be told: nothing is written into the vault, and what waits on the device is only written encrypted.
    case unknown
}

extension VaultSession {
    /// How the attachments of `note` (which need not exist) are written. The one decision for storing them and for
    /// what waits on the device until it can be stored. Also a readable note that reached a protected folder from
    /// outside, and a note whose folder of attachments is protected, have encrypted ones.
    func protectionOfAttachments(of note: String) -> FileProtection {
        let folder = VaultPath.join(VaultPath.parent(of: note), AttachmentNaming.folderName)
        if isProtectedNote(note) || isInLockedFolder(folder) { return .encrypted }
        return isProtectionUnclear(of: folder) ? .unknown : .readable
    }

    /// The same for a note that will be made in `folder`.
    func protectionOfAttachments(inFolder folder: String) -> FileProtection {
        protectionOfAttachments(of: VaultPath.join(folder, "New.md"))
    }
}

import Foundation

/// Errors thrown by VaultKit.
public enum VaultError: Error, Equatable, Sendable {
    /// The relative path is empty, absolute, contains `..`, or points into a protected area (`.note62`, `.trash`).
    case invalidPath(String)
    /// The item does not exist.
    case notFound(String)
    /// The destination already exists.
    case alreadyExists(String)
    /// The path goes through (or is) a symbolic link. VaultKit never follows symbolic links.
    case symbolicLink(String)
    /// The file is not valid UTF-8.
    case notUTF8(String)
    /// The file is larger than the limit the caller gave; nothing beyond the limit was read.
    case fileTooLarge(String)
    /// `.note62/vault.json` is unreadable or malformed.
    case invalidManifest(String)
    /// The vault was created by a newer version of the format than this build understands.
    case unsupportedFormatVersion(Int)
    /// The note changed since the caller read it (or was removed), so a conditional replace wrote nothing.
    case conflict(String)
    /// The vault folder is no longer the folder that was opened: it was moved, deleted, or replaced by another
    /// folder or a symbolic link. Nothing is read, written or scanned; open the vault again.
    case vaultRootChanged(String)
    /// `.trash` exists but is not a folder (or is a link), so nothing can be moved into it.
    case trashUnavailable(String)
    /// No free name was found in the trash after many numbered attempts.
    case noFreeName(String)
    /// The note is being locked (encrypted in place, docs/16), so nothing is written to it now.
    case noteBeingLocked(String)
    /// The content of the file is not on this device (iCloud Drive or another provider): nothing was read or
    /// written, the file is neither deleted nor empty.
    case notDownloaded(String)
    /// `.note62/settings.json` is there and cannot be read, so the ignore rules are not known.
    case unreadableSettings(String)
    /// `.note62/settings.json` is not a JSON object or its `ignore` is not a list of texts.
    case damagedSettings(String)
    /// The settings of a journal, or the notes that tell where it was, cannot be read or written. Nothing was moved: the
    /// journal would become an ordinary folder that agents read (ADR 0015).
    case journalMarksUnavailable(String)
    /// Any other file system failure (the message holds the system description).
    case io(path: String, message: String)
}

extension VaultError {
    /// Why the vault does not open because of `.note62/settings.json`, for the tools and the server, which have no
    /// localization; `nil` for any other error.
    public var settingsRefusal: String? {
        let reason: String
        switch self {
        case .unreadableSettings(let file): reason = "\(file) cannot be read"
        case .damagedSettings(let file):
            reason = "\(file) is damaged (not a JSON object, or \"ignore\" is not a list of texts)"
        case .notDownloaded("settings.json"): reason = ".note62/settings.json is not downloaded from the cloud yet"
        default: return nil
        }
        return reason + ": the vault is not opened, as the folders it ignores are not known"
    }

    static func io(_ path: String, _ error: Error) -> VaultError {
        .io(path: path, message: (error as NSError).localizedDescription)
    }
}

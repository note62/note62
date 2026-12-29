import Foundation
import IndexKit
import VaultKit

// Texts of a rename, a move and the trash that both apps show; the app translates them (see `AppStrings.swift`).

/// Texts of what VaultKit refuses when something goes to the trash or comes back.
enum TrashErrorText {
    static func message(_ error: Error) -> String {
        guard case VaultError.journalMarksUnavailable = error else { return (error as NSError).localizedDescription }
        return String(
            localized: """
                The settings of a journal cannot be read or saved, so nothing was moved. Check the access to the vault \
                and that its files are downloaded, then try again.
                """)
    }
}

/// Texts of the failures of a rename or a move.
public enum RefactorText {
    public static func message(_ error: RefactorError) -> String {
        switch error {
        case .indexUnavailable:
            String(localized: "The links to this item are not known yet. Wait until the vault is indexed.")
        case .invalidName: String(localized: "The name cannot be used as a file name.")
        case .unsavedConflict: String(localized: "Settle the conflict with the file on disk first.")
        case .lockedNote: String(localized: "Unlock the password protected notes first.")
        case .closedJournal:
            String(localized: "This belongs to a protected journal. Open the journal first.")
        case .protectedAttachment:
            String(
                localized:
                    "Protected attachments, and folders that hold them, cannot be renamed or moved yet: the links to them would break."
            )
        case .noteBeingLocked: String(localized: "The note is being locked, so nothing was written.")
        case .beingTrashed: String(localized: "The item is being moved to the trash, so nothing was written.")
        case .refactor(let failure): message(failure)
        case .other(let message): message
        }
    }

    private static func message(_ error: LinkRefactorError) -> String {
        switch error {
        case .notFound(let path): String(localized: "“\(path)” no longer exists.")
        case .destinationExists(let path): String(localized: "“\(path)” exists already. Nothing was replaced.")
        case .invalidDestination: String(localized: "The new name or place cannot be used.")
        case .movedIntoItself: String(localized: "A folder cannot be moved into itself.")
        case .planChanged(let path):
            String(localized: "“\(path)” changed since the preview. Try again.")
        case .rewriteFailed(let path, _): String(localized: "A link in “\(path)” could not be rewritten.")
        case .failed(let path, _, let rolledBack):
            if rolledBack {
                String(localized: "“\(path)” could not be changed. Everything was put back as it was.")
            } else {
                String(localized: "“\(path)” could not be changed, and putting everything back failed.")
            }
        }
    }

    public static func warning(_ warning: LinkWarning) -> String {
        switch warning.kind {
        case .cannotKeepLink: String(localized: "A link in “\(warning.path)” cannot be kept pointing to the same file.")
        case .attachmentNotMoved: String(localized: "The attachment “\(warning.path)” stays where it is.")
        case .unreadableNote: String(localized: "“\(warning.path)” cannot be read, so its links are not fixed.")
        }
    }

    public static func summary(_ preview: RefactorPreview) -> String {
        if preview.changedNoteCount == 0 { return String(localized: "No other note has to change.") }
        return String(
            localized: "Links to rewrite: \(preview.rewrittenLinkCount), in notes: \(preview.changedNoteCount).")
    }

    public static func done(_ outcome: RefactorOutcome) -> String {
        var name = VaultPath.name(of: outcome.destination)
        if name.lowercased().hasSuffix(".md") { name.removeLast(3) }
        switch outcome.request {
        case .rename: return String(localized: "Renamed to “\(name)”.")
        case .move: return String(localized: "Moved “\(name)”.")
        }
    }
}

/// Texts of the failures of the trash and of the pins.
public enum ItemText {
    public static func message(_ error: ItemError) -> String {
        switch error {
        case .notFound(let path): String(localized: "“\(path)” no longer exists.")
        case .lockedNote: String(localized: "Unlock the password protected notes first.")
        case .closedJournal:
            String(localized: "This belongs to a protected journal. Open the journal first.")
        case .unsavedChanges: String(localized: "The note could not be saved, so it was not moved to the trash.")
        case .unsavedConflict: String(localized: "Settle the conflict with the file on disk first.")
        case .beingLocked: String(localized: "The note is being protected with a password. Try again in a moment.")
        case .beingMoved: String(localized: "The item is already being moved to the trash.")
        case .invalidName: String(localized: "The name cannot be used as a file name.")
        case .alreadyExists(let path): String(localized: "“\(path)” exists already. Nothing was replaced.")
        case .restoreTargetExists(let path):
            String(localized: "“\(path)” exists again. The item stays in the trash of the vault.")
        case .other(let message): message
        }
    }
}

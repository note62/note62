import Foundation
import VaultKit

// Texts that both apps show. They are looked up in the string catalog of the app (`String(localized:)` uses the
// main bundle), so each app translates them.

extension WelcomeNote {
    /// The sample note of a new vault: the text in the language of the app, the file name by the rule of names in a
    /// vault (``TextLanguage/vaultName(en:cs:)``).
    public static func localized(in language: TextLanguage = .ofApp) -> WelcomeNote {
        WelcomeNote(
            fileName: language.vaultName(en: "Welcome to Note62.md", cs: "Vítej v Note62.md"),
            text: String(localized: "welcome.note.body"))
    }
}

public enum OpenFailureText {
    public static func title(_ failure: OpenFailure?) -> String {
        String(localized: "Cannot open vault “\(failure?.vaultName ?? "")”")
    }

    public static func message(_ failure: OpenFailure) -> String {
        switch failure {
        case .bookmarkUnresolvable:
            String(localized: "Note62 no longer has access to this folder. Choose it again with Open Vault.")
        case .folderMissing:
            String(localized: "The folder no longer exists or was moved. Choose it again with Open Vault.")
        case .inTrash:
            String(
                localized:
                    "The folder of this vault is in the Trash. Restore it in Finder and open it again, or remove it from the list."
            )
        case .newerFormat:
            String(localized: "This vault was created by a newer version of Note62. Update the app to open it.")
        case .settingsUnreadable:
            String(
                localized: """
                    The file .note62/settings.json cannot be read now, so Note62 does not know which folders to \
                    ignore. If it is stored in iCloud Drive, wait until it is downloaded, then try again.
                    """)
        case .settingsDamaged:
            String(
                localized: """
                    The file .note62/settings.json is damaged, so Note62 does not know which folders to ignore. \
                    Fix the file, then try again.
                    """)
        case .other(_, let message):
            message
        }
    }
}

/// Why a note cannot be shown.
public enum NoteFailureText {
    public static func message(_ failure: NoteFailure) -> String {
        switch failure {
        case .notFound: String(localized: "The note no longer exists.")
        case .notUTF8: String(localized: "The file is not valid UTF-8 text.")
        case .symbolicLink: String(localized: "The note is a symbolic link, which Note62 does not follow.")
        case .tooLarge: String(localized: "The file is too large to be shown as a note.")
        case .notDownloaded:
            String(localized: "The note is being downloaded. It opens when it is on this device.")
        case .other(let message): message
        }
    }
}

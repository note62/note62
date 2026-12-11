import Foundation

// Texts that both apps show. They are looked up in the string catalog of the app (`String(localized:)` uses the
// main bundle), so each app translates them.

extension WelcomeNote {
    /// The sample note of a new vault in the language of the app.
    public static func localized() -> WelcomeNote {
        WelcomeNote(
            fileName: String(localized: "welcome.note.fileName"),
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
            String(localized: "Note62 no longer has access to this folder. Choose it again with Open Folder.")
        case .folderMissing:
            String(localized: "The folder no longer exists or was moved. Choose it again with Open Folder.")
        case .newerFormat:
            String(localized: "This vault was created by a newer version of Note62. Update the app to open it.")
        case .other(_, let message):
            message
        }
    }
}

import Foundation

// The words of the actions on a selection of items (docs/09, "Soubory"); the app translates them (see
// `AppStrings.swift`).

public enum BulkText {
    /// The notice after a move of several items to the trash.
    public static func trashed(_ count: Int) -> String {
        String(localized: "\(count) items moved to the trash")
    }

    /// The notice after a move of several items.
    public static func moved(_ count: Int) -> String {
        String(localized: "Moved \(count) items.")
    }

    /// The title of the dialog that moves several items.
    public static func moveTitle(_ count: Int) -> String {
        String(localized: "Move \(count) items")
    }

    /// The question before the items that include a folder go to the trash.
    public static func trashQuestion(_ count: Int) -> String {
        String(localized: "Move \(count) items to the trash?")
    }

    /// What the question says goes to the trash: the notes in the folders, and the other files when there are some.
    public static func trashMessage(notes: Int, attachments: Int) -> String {
        if attachments > 0 {
            return String(
                localized:
                    // swiftlint:disable:next line_length
                    "The selection goes to the trash of the vault, with the notes (\(notes)) and other files (\(attachments)) in its folders."
            )
        }
        return String(
            localized: "The selection goes to the trash of the vault, with the notes (\(notes)) in its folders.")
    }

    /// The text of one failure: the item and why.
    public static func message(_ failure: BulkFailure) -> String {
        let why =
            switch failure.reason {
            case .item(let error): ItemText.message(error)
            case .refactor(let error): RefactorText.message(error)
            }
        return "“\(failure.name)”: \(why)"
    }

    /// What did not go, one item to a line; `header` says what was not done.
    public static func failures(_ failures: [BulkFailure], header: String) -> String {
        ([header] + failures.map { "• " + message($0) }).joined(separator: "\n")
    }

    public static func notMoved(_ failures: [BulkFailure]) -> String {
        Self.failures(failures, header: String(localized: "Not moved:"))
    }

    public static func notTrashed(_ failures: [BulkFailure]) -> String {
        Self.failures(failures, header: String(localized: "Not moved to the trash:"))
    }
}

import AppIntents
import SharedUI

/// An intent that did nothing, with a message Shortcuts and Siri show.
struct NoteIntentError: Error, CustomLocalizedStringResourceConvertible {
    let failure: NoteIntentFailure

    var localizedStringResource: LocalizedStringResource {
        switch failure {
        case .noVault: "Open a vault in Note62 first."
        case .empty: "There is nothing to write."
        case .locked: "The Inbox is locked. Nothing was written."
        case .dailyNotesOff: "Daily notes are switched off in this vault."
        case .notFound(let name): "No note is called “\(name)”."
        case .ambiguous(let name, let titles): "More notes fit “\(name)”: \(titles.joined(separator: ", "))."
        case .failed: "The note could not be written."
        }
    }
}

/// Runs an intent action and turns what it throws into a ``NoteIntentError``.
@MainActor
func performNoteIntent<T>(_ action: (VaultSession) async throws -> T) async throws -> T {
    do {
        return try await action(try await NoteIntentHost.session())
    } catch let failure as NoteIntentFailure {
        throw NoteIntentError(failure: failure)
    }
}

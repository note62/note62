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
        case .protectionUnclear:
            "It is not known yet which folders are protected, so nothing was written. Try again in a moment."
        case .dailyNotesOff: "Daily notes are switched off in this vault."
        case .notFound(let name): "No note is called “\(name)”."
        case .ambiguous(let name, let titles): "More notes fit “\(name)”: \(titles.joined(separator: ", "))."
        case .indexNotReady: "The notes are still being indexed. Try again in a moment."
        case .failed: "The note could not be written."
        }
    }
}

/// Runs an intent action and turns what it throws into a ``NoteIntentError``. `needsIndex`: the action looks notes up
/// by name. `opensNote`: the action shows a note, so the navigation of the app follows it (on the phone it has to
/// leave the list for the editor, like for a note opened by a restored window). A cancelled intent writes nothing and
/// opens nothing: the cancellation is checked before the action and again before the navigation.
@MainActor
func performNoteIntent<T>(
    needsIndex: Bool = false, opensNote: Bool = false, _ action: (VaultSession) async throws -> T
) async throws -> T {
    do {
        let session = try await NoteIntentHost.session(needsIndex: needsIndex)
        try Task.checkCancellation()
        let result = try await action(session)
        if opensNote { SceneOpenedNotes.announce(session) }
        return result
    } catch let failure as NoteIntentFailure {
        throw NoteIntentError(failure: failure)
    }
}

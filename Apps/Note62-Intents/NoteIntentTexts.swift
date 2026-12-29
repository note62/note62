import AppIntents
import SharedUI
import VaultKit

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
        case .noteGone: "The note is not there any more, or Shortcuts may not use it."
        case .folderGone: "The folder is not there any more, or Shortcuts may not use it."
        case .templateGone: "The template is not there any more, or Shortcuts may not use it."
        case .journalGone: "The journal is not there any more, or Shortcuts may not use it."
        case .journalKeysMissing: "The journal is protected and its key cannot be read. Nothing was written."
        case .notSaved: "The note is open and cannot be saved. Open it in Note62 and try again."
        case .habitHasRecord: "The habit is already checked for that day. The value was not written."
        case .deviceLocked: "Unlock the device and try again. Nothing was written."
        case .indexNotReady: "The notes are still being indexed. Try again in a moment."
        case .failed: "The note could not be written."
        }
    }
}

/// Runs an intent action in a window and turns what it throws into a ``NoteIntentError``. `vault`: the vault of the note
/// the action is about, `nil` for the one the window has. `opensNote`: the action shows a note, so its window comes to
/// the front (`IntentPlatform.show`). A cancelled intent writes nothing and opens nothing: the cancellation is checked
/// before the action and again before the navigation.
@MainActor
func performNoteIntent<T>(
    vault: UUID? = nil, opensNote: Bool = false, _ action: (VaultSession) async throws -> T
) async throws -> T {
    do {
        let session: VaultSession
        if let vault {
            session = try await NoteIntentHost.session(of: vault)
        } else {
            session = try await NoteIntentHost.session(needsIndex: false)
        }
        try Task.checkCancellation()
        let result = try await action(session)
        if opensNote { IntentPlatform.show(session) }
        return result
    } catch let failure as NoteIntentFailure {
        throw NoteIntentError(failure: failure)
    }
}

/// Runs an intent action that shows nothing, without bringing the app to the front (``IntentVaults``), and turns what it
/// throws into a ``NoteIntentError``. `vault`: `nil` for the vault used last. `needsIndex`: the action looks notes up.
@MainActor
func performInBackground<T>(
    vault: UUID? = nil, needsIndex: Bool = false, writes: Bool,
    _ action: @MainActor (VaultSession) async throws -> T
) async throws -> T {
    do {
        guard let vault = vault ?? NoteIntentHost.currentVaultID else { throw NoteIntentFailure.noVault }
        return try await IntentPlatform.background.run(in: vault, needsIndex: needsIndex, writes: writes, action)
    } catch let failure as NoteIntentFailure {
        throw NoteIntentError(failure: failure.onDevice(locked: !IntentPlatform.isUnlocked))
    }
}

/// ``performInBackground(vault:needsIndex:writes:_:)`` for what goes to the Inbox: when the device is locked and the
/// vault cannot be read, `text` waits for the app (`IntentPlatform.leave`).
/// - Returns: whether it waits.
@MainActor
func performOrLeave(
    _ kind: IntentRecord.Kind, _ text: String, _ action: @MainActor (VaultSession) async throws -> Void
) async throws -> Bool {
    let vault = NoteIntentHost.currentVaultID
    do {
        try await performInBackground(vault: vault, writes: true, action)
        return false
    } catch let error as NoteIntentError where error.failure == .deviceLocked {
        guard let vault else { throw NoteIntentError(failure: .noVault) }
        try IntentPlatform.leave(kind, text, vault: vault)
        return true
    }
}

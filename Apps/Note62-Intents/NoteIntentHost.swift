import Foundation
import SharedUI

// The files of this folder belong to the iPhone and iPad app and to both Mac apps. What differs between the systems is
// `IntentPlatform`, which every app has for itself: its windows (`models`, `prepareWindow`, `show`), the vault without a
// window (`background`), the lock of the device (`isUnlocked`, `leave`) and the excluded folders (`exclusions`).

/// Gives the App Intents their vault. An intent that shows a note takes a window: it uses the first one that has a
/// vault and waits a little for the vault to open when the intent started the app. An intent that shows nothing runs
/// without a window (`IntentPlatform.background`).
@MainActor
enum NoteIntentHost {
    /// How long an intent waits for the vault (`attempts` looks, `pause` apart).
    private static let attempts = 100
    private static let pause = Duration.milliseconds(150)

    /// The vault an intent means when it names none: the one of the window the user works in, else the one used last.
    static var currentVaultID: UUID? {
        NoteLinkOpener.shared.activeModel?.session?.vault.id ?? UserDefaultsVaultStore().lastVaultID
    }

    /// The session of an open vault that is ready for the intent (`needsIndex`: the index of the notes has settled).
    /// - Throws: ``NoteIntentFailure/noVault`` when there is none in time (``NoteIntentFailure/indexNotReady`` when
    ///   only the index is missing), and `CancellationError` when the intent is cancelled.
    static func session(needsIndex: Bool) async throws -> VaultSession {
        IntentPlatform.prepareWindow()
        let found = try await NoteIntentWaiting.firstValue(
            attempts: attempts,
            poll: {
                IntentPlatform.models.lazy.compactMap(\.session)
                    .first { $0.isReadyForIntent(needsIndex: needsIndex) }
            },
            pause: { try await Task.sleep(for: pause) })
        if let found { return found }
        let loaded = IntentPlatform.models.contains {
            $0.session.map { $0.isReadyForIntent(needsIndex: false) } == true
        }
        throw loaded ? NoteIntentFailure.indexNotReady : NoteIntentFailure.noVault
    }

    /// The session of a window that shows the vault `vaultID`. When none does, the window the user works in opens it,
    /// like for a link to a note, also from the welcome screen.
    static func session(of vaultID: UUID) async throws -> VaultSession {
        IntentPlatform.prepareWindow()
        // A window is there for links once it has restored its vault or has none.
        let window = try await NoteIntentWaiting.firstValue(
            attempts: attempts,
            poll: { NoteLinkOpener.shared.activeModel ?? NoteLinkOpener.shared.openModels.first },
            pause: { try await Task.sleep(for: pause) })
        guard let window else { throw NoteIntentFailure.noVault }
        if !IntentPlatform.models.contains(where: { $0.session?.vault.id == vaultID }) {
            guard await window.open(recentID: vaultID) else { throw NoteIntentFailure.noVault }
        }
        let found = try await NoteIntentWaiting.firstValue(
            attempts: attempts,
            poll: {
                let active = NoteLinkOpener.shared.activeModel?.session
                return ([active] + IntentPlatform.models.map(\.session)).lazy.compactMap { $0 }
                    .first { $0.vault.id == vaultID && $0.isReadyForIntent(needsIndex: true) }
            },
            pause: { try await Task.sleep(for: pause) })
        guard let found else { throw NoteIntentFailure.indexNotReady }
        return found
    }
}

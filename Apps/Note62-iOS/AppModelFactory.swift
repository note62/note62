import Foundation
import SharedUI
import SyncKit

/// The model of the app as a scene and the background refresh build it: the vaults the user remembers, the
/// synchronization with its accounts in `Application Support` and its secrets in the Keychain, and the Keychain with
/// Face ID for the locked notes.
@MainActor
enum AppModelFactory {
    static func make() -> AppModel {
        AppModel(
            store: UserDefaultsVaultStore(), container: .app, welcomeNote: { WelcomeNote.localized() },
            indexLocation: .standard,
            readsAttachments: AttachmentSearchPreference.isOn(),
            recentsStore: UserDefaultsNoteRecentsStore(), workspaceStore: UserDefaultsWorkspaceStore(),
            trashSweepStore: UserDefaultsTrashSweepStore(), lockServices: .app, syncServices: .live(),
            applicationSupport: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
            agentTokens: .live)
    }
}

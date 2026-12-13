import SharedUI
import SyncKit

/// The model of the app as a scene and the background refresh build it: the vaults the user remembers, the
/// synchronization with its accounts in `Application Support` and its secrets in the Keychain.
@MainActor
enum AppModelFactory {
    static func make() -> AppModel {
        AppModel(
            store: UserDefaultsVaultStore(), welcomeNote: { WelcomeNote.localized() }, indexLocation: .standard,
            recentsStore: UserDefaultsNoteRecentsStore(), workspaceStore: UserDefaultsWorkspaceStore(),
            trashSweepStore: UserDefaultsTrashSweepStore(), syncServices: .live())
    }
}

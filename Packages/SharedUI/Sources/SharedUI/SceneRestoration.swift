import Foundation

/// What one window (scene) of the iPad shows: a vault and a note. It is kept with the scene (`SceneStorage`), so a
/// restart brings every window back with its own note, and it travels in the `NSUserActivity` that opens a note in
/// a new window.
public struct SceneRestoration: Equatable, Sendable {
    public var vaultID: UUID
    public var notePath: String?
    /// The place of the phone layout that comes back with the window, if it is one that does (``AppPlace/stored``).
    public var place: AppPlace?

    public init(vaultID: UUID, notePath: String?, place: AppPlace? = nil) {
        self.vaultID = vaultID
        self.notePath = notePath
        self.place = place
    }

    /// The type of the activity that opens a window.
    public static let activityType = "com.note62.app.window"

    private static let vaultKey = "vault"
    private static let noteKey = "note"

    public var userInfo: [String: String] {
        var info = [Self.vaultKey: vaultID.uuidString]
        if let notePath { info[Self.noteKey] = notePath }
        return info
    }

    public init?(userInfo: [AnyHashable: Any]?) {
        guard let text = userInfo?[Self.vaultKey] as? String, let id = UUID(uuidString: text) else { return nil }
        self.init(vaultID: id, notePath: userInfo?[Self.noteKey] as? String)
    }

    /// The two strings of `SceneStorage` (empty: nothing is stored).
    public var stored: (vault: String, note: String) { (vaultID.uuidString, notePath ?? "") }

    public init?(storedVault: String, storedNote: String, storedPlace: String = "") {
        guard let id = UUID(uuidString: storedVault) else { return nil }
        self.init(
            vaultID: id, notePath: storedNote.isEmpty ? nil : storedNote, place: AppPlace(stored: storedPlace))
    }

    /// What the window does next to come back to the state.
    public enum Step: Equatable, Sendable {
        /// A vault is being opened: ask again when that is done.
        case wait
        /// Open the vault of the state first (a window of another vault is restored), then ask again.
        case switchVault(UUID)
        case openNote(String)
        /// Nothing (more) to restore: the state is used up, or it cannot be restored.
        case done
    }

    /// - Parameters:
    ///   - openVault: the vault the window has open now (nil: none).
    ///   - isOpening: a vault is being opened.
    ///   - knownVaults: the vaults the app remembers.
    ///   - alreadySwitched: the window already switched to the vault of the state once; a vault that does not open
    ///     is not asked for again.
    ///   - noteExists: whether the note is still in the vault that is open.
    public func step(
        openVault: UUID?, isOpening: Bool, knownVaults: Set<UUID>, alreadySwitched: Bool,
        noteExists: (String) -> Bool
    ) -> Step {
        if isOpening { return .wait }
        if openVault != vaultID, alreadySwitched || !knownVaults.contains(vaultID) { return .done }
        // No vault is open (the shared "last vault" can be gone, because another window closed its vault): the window
        // opens the vault of its state.
        guard let openVault else { return .switchVault(vaultID) }
        if openVault == vaultID {
            guard let notePath, noteExists(notePath) else { return .done }
            return .openNote(notePath)
        }
        return .switchVault(vaultID)
    }
}

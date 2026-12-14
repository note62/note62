/// The parts of Settings › Vault (Mac, docs/09): the pane shows one of them at a time, so none needs long scrolling.
public enum VaultSettingsSection: String, CaseIterable, Identifiable, Sendable {
    /// The roles of the folders and the button that creates the PARA structure.
    case roles
    /// Search by meaning and in images and PDFs.
    case search

    public var id: String { rawValue }

    /// The key of the part that was shown last (the window remembers it between openings).
    public static let storageKey = "vaultSettingsSection"

    /// The part shown when nothing (or something unknown) was stored.
    public static let `default`: VaultSettingsSection = .roles

    /// The part in a stored value; anything unknown is the default part.
    public init(stored: String?) {
        self = stored.flatMap(VaultSettingsSection.init(rawValue:)) ?? .default
    }
}

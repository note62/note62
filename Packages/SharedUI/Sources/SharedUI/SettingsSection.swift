import Foundation

/// The sections of the Settings window of the Mac app (docs/09): the list on the left shows them in groups and the
/// right side shows one of them at a time.
public enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    // Application
    case general
    case appearance
    case editor
    case tasks
    // Vault
    /// The roles of the folders and the button that creates the PARA structure.
    case folders
    case homePage
    /// Search by meaning and in images and PDFs.
    case search
    case security
    case sync
    // Agent
    case agent
    // Advanced
    case diagnostics

    public var id: String { rawValue }

    /// The groups of the list on the left, in their order.
    public enum Group: CaseIterable, Identifiable, Sendable {
        case application
        case vault
        case agent
        case advanced

        public var id: Self { self }

        /// The sections of the group, in the order of the list.
        public var sections: [SettingsSection] { SettingsSection.allCases.filter { $0.group == self } }
    }

    public var group: Group {
        switch self {
        case .general, .appearance, .editor, .tasks: .application
        case .folders, .homePage, .search, .security, .sync: .vault
        case .agent: .agent
        case .diagnostics: .advanced
        }
    }

    /// Whether the section edits the vault of the window the user was in last (the bar with its name is shown above).
    public var appliesToVault: Bool {
        switch self {
        case .general, .appearance, .editor, .tasks: false
        default: true
        }
    }

    /// The key of the section that was shown last (the window remembers it between openings, and the app sets it
    /// before it opens the window on a given section).
    public static let storageKey = "settingsTab"

    /// The key under which the previous Settings › Vault pane remembered its part.
    public static let legacyVaultPartKey = "vaultSettingsSection"

    /// The section shown when nothing (or something unknown) was stored.
    public static let `default`: SettingsSection = .general

    /// The section in a stored value. The tab of the old window named `vault` was split: it is the folders.
    /// Anything unknown is General.
    public init(stored: String?) {
        if stored == "vault" {
            self = .folders
        } else {
            self = stored.flatMap(SettingsSection.init(rawValue:)) ?? .default
        }
    }

    /// Once, when the window opens: the old tab `vault` stored by the previous version becomes the section it
    /// showed last (the folders, or the search), and the key of that part is removed, so that a later `vault` (a
    /// debug argument, an old link) does not follow a stale value.
    public static func migrateLegacyStorage(in defaults: UserDefaults = .standard) {
        if defaults.string(forKey: storageKey) == "vault" {
            let part = defaults.string(forKey: legacyVaultPartKey)
            defaults.set((part == "search" ? SettingsSection.search : .folders).rawValue, forKey: storageKey)
        }
        defaults.removeObject(forKey: legacyVaultPartKey)
    }
}

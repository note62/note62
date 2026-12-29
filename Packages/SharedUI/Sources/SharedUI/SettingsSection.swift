import Foundation

/// The sections of the Settings window of the Mac app (docs/09): the list on the left shows them in groups and the
/// right side shows one of them at a time.
public enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    // Application
    case general
    case appearance
    case editor
    case tasks
    /// Everything about the icon in the menu bar (docs/09).
    case menuBar
    /// The voluntary support of the development and its reminder (docs/23).
    case support
    // Vault
    /// The roles of the folders and the button that creates the PARA structure.
    case folders
    case homePage
    /// Search by meaning.
    case search
    /// The attachment folders in the tree and the search in the text of attachments (#907).
    case attachments
    case security
    case sync
    // Agent
    /// The agents of the panel, the direct API and the remote agents. Before the group was split this was the one
    /// section `agent`, so the stored name `agent` opens it (`init(stored:)`).
    case agents
    /// `AGENTS.md`, the rules of the vault for agents.
    case agentRules
    /// The MCP server for an external agent.
    case mcp
    /// The history of conversations, the output folder and the privacy.
    case agentHistory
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
        case .general, .appearance, .editor, .tasks, .menuBar, .support: .application
        case .folders, .homePage, .search, .attachments, .security, .sync: .vault
        case .agents, .agentRules, .mcp, .agentHistory: .agent
        case .diagnostics: .advanced
        }
    }

    /// Whether the section edits the vault of the window the user was in last (the bar with its name is shown above).
    public var appliesToVault: Bool {
        switch self {
        case .general, .appearance, .editor, .tasks, .menuBar, .support: false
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

    /// The one `agent` section of the earlier window, which is the first page of the group now (other code that
    /// opens "the agent settings" keeps using it).
    public static let agent: SettingsSection = .agents

    /// The section in a stored value. The tab of the old window named `vault` was split: it is the folders. The
    /// section `agent` was split too: it is the agents. Anything unknown is General.
    public init(stored: String?) {
        if stored == "vault" {
            self = .folders
        } else if stored == "agent" {
            self = .agents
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
        if defaults.string(forKey: storageKey) == "agent" {
            defaults.set(SettingsSection.agents.rawValue, forKey: storageKey)
        }
        defaults.removeObject(forKey: legacyVaultPartKey)
    }
}

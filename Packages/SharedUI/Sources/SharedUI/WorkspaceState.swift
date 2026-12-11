import Foundation

/// What is restored when a vault is opened again: the tabs with their histories and the expanded folders.
public struct SavedWorkspace: Codable, Equatable, Sendable {
    public var tabs: [NoteTab]
    public var activeTab: UUID?
    public var expanded: [String]

    public init(tabs: [NoteTab] = [], activeTab: UUID? = nil, expanded: [String] = []) {
        self.tabs = tabs
        self.activeTab = activeTab
        self.expanded = expanded
    }
}

/// Remembers the workspace of every vault.
@MainActor
public protocol WorkspaceStore: AnyObject {
    func load(vault: UUID) -> SavedWorkspace?
    func save(_ workspace: SavedWorkspace, vault: UUID)
}

/// Keeps the workspaces in `UserDefaults` (JSON, one value per vault).
@MainActor
public final class UserDefaultsWorkspaceStore: WorkspaceStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load(vault: UUID) -> SavedWorkspace? {
        defaults.data(forKey: key(vault)).flatMap { try? JSONDecoder().decode(SavedWorkspace.self, from: $0) }
    }

    public func save(_ workspace: SavedWorkspace, vault: UUID) {
        guard let data = try? JSONEncoder().encode(workspace) else { return }
        defaults.set(data, forKey: key(vault))
    }

    private func key(_ vault: UUID) -> String { "workspace.\(vault.uuidString)" }
}

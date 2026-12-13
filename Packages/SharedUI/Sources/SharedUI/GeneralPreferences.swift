import VaultKit

/// The mode a note is shown in when it is opened (Settings › General, docs/09).
public enum DefaultViewMode: String, CaseIterable, Identifiable, Sendable {
    /// Keep whatever mode the person used last (the behavior before the setting existed).
    case lastUsed
    case editor
    case split
    case preview

    public var id: String { rawValue }

    public static let storageKey = "defaultViewMode"

    /// The choice in a stored value; anything unknown is "last used".
    public init(stored: String?) {
        self = stored.flatMap(DefaultViewMode.init(rawValue:)) ?? .lastUsed
    }

    /// The mode the choice forces, nil for "last used".
    public var fixedMode: ViewMode? {
        switch self {
        case .lastUsed: nil
        case .editor: .editor
        case .split: .split
        case .preview: .preview
        }
    }

    /// The mode to show after the open note changed from `previousPath` to `newPath`.
    ///
    /// A note counts as newly opened when it is a different note than before or nothing was open (a vault opened,
    /// a view or an empty tab replaced by a note). Choosing the mode by hand keeps it until the next such change.
    public func mode(current: ViewMode, previousPath: String?, newPath: String?) -> ViewMode {
        guard let fixed = fixedMode, let newPath else { return current }
        if let previousPath, VaultPath.normalized(previousPath) == VaultPath.normalized(newPath) { return current }
        return fixed
    }
}

/// What the app does when it starts (Settings › General, docs/09).
public enum StartupBehavior: String, CaseIterable, Identifiable, Sendable {
    /// Open the vault used last, with its tabs and expanded folders (the behavior before the setting existed).
    case restore
    /// Show the welcome window with the list of vaults; nothing is opened.
    case empty

    public var id: String { rawValue }

    public static let storageKey = "startupBehavior"

    /// The choice in a stored value; anything unknown is "restore".
    public init(stored: String?) {
        self = stored.flatMap(StartupBehavior.init(rawValue:)) ?? .restore
    }

    /// Whether the vault used last is opened at the start.
    public var restoresLastVault: Bool { self == .restore }
}

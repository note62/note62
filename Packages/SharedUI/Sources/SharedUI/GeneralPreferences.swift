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

    /// The mode to show when a note was newly opened (`VaultSession.noteOpenCount` went up).
    public func mode(current: ViewMode) -> ViewMode { fixedMode ?? current }
}

/// Settings of the editor that the Mac and the iOS app share (Settings › Editor).
public enum EditorPreferences {
    /// Off by default: the preview and the exports draw a single line break as `<br>` (docs/02). Stored once changed.
    public static let strictLineBreaksKey = "editorStrictLineBreaks"
    /// The size of the text of a note (`TextSize`). On the Mac the size of the editor; on the iPhone and iPad it
    /// scales the size the system asks for (`SystemTextSize`). Stored once changed.
    public static let textSizeKey = "editorFontSize"
}

/// What the app does when it starts (Settings › General, docs/09).
public enum StartupBehavior: String, CaseIterable, Identifiable, Sendable {
    /// Open the vault used last, with its tabs and expanded folders (the behavior before the setting existed).
    case restore
    /// Open the vault used last with its home page only, without the tabs (#1206).
    case homePage
    /// Show the welcome window with the list of vaults; nothing is opened.
    case empty

    public var id: String { rawValue }

    public static let storageKey = "startupBehavior"

    /// The choice in a stored value; anything unknown is "restore".
    public init(stored: String?) {
        self = stored.flatMap(StartupBehavior.init(rawValue:)) ?? .restore
    }

    /// Whether the vault used last is opened at the start.
    public var restoresLastVault: Bool { self != .empty }
}

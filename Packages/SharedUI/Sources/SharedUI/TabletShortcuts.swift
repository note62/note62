import EditorKit
import Foundation

/// The shortcuts of the app on the hardware keyboard of the iPad, the same keys as on the Mac (docs/09, "Zkratky").
/// This is the one list: the app builds its menu (the one that shows when ⌘ is held) from it, and the tests check it
/// against the shortcuts of the editor and of the system. The formatting shortcuts are not here, they belong to the
/// editor (`EditorKeyMap`).
public enum TabletShortcut: String, CaseIterable, Identifiable, Sendable {
    case newNote
    case newWindow
    case openNoteInNewWindow
    case quickOpen
    case search
    case closeWindow
    case editorPreview
    case sideBySide
    case back
    case forward
    case today
    case previousDay
    case nextDay
    case openVault
    case favorite
    case archive
    case lockAll
    case agent
    case settings
    case print
    case attachment
    case outline
    case links
    case properties
    case toggleSidebar

    public var id: String { rawValue }

    /// The menu the shortcut belongs to.
    public enum Group: Sendable {
        case app
        case file
        case view
        case go
    }

    public var group: Group {
        switch self {
        case .newNote, .newWindow, .openNoteInNewWindow, .quickOpen, .search, .closeWindow, .openVault, .favorite,
            .archive, .lockAll, .print, .attachment:
            .file
        case .editorPreview, .sideBySide, .agent, .outline, .links, .properties, .toggleSidebar: .view
        case .settings: .app
        case .back, .forward, .today, .previousDay, .nextDay: .go
        }
    }

    /// The keys. They are the ones of the Mac menu (`Note62Commands`); the Mac has no shortcut for opening the note
    /// in a window of its own (there it is a double click on the tab), so that one is ⌥⌘N.
    public var chord: KeyChord {
        switch self {
        case .newNote: KeyChord("n", .command)
        case .newWindow: KeyChord("n", [.command, .shift])
        case .openNoteInNewWindow: KeyChord("n", [.command, .option])
        case .quickOpen: KeyChord("o", .command)
        case .search: KeyChord("k", .command)
        case .closeWindow: KeyChord("w", .command)
        case .editorPreview: KeyChord("e", .command)
        case .sideBySide: KeyChord("e", [.command, .shift])
        case .back: KeyChord("[", .command)
        case .forward: KeyChord("]", .command)
        case .today: KeyChord("d", .command)
        case .previousDay: KeyChord("left", [.command, .option])
        case .nextDay: KeyChord("right", [.command, .option])
        case .openVault: KeyChord("o", [.command, .shift])
        case .favorite: KeyChord("b", [.command, .shift])
        case .archive: KeyChord("a", [.command, .control])
        case .lockAll: KeyChord("l", .command)
        case .agent: KeyChord("a", [.command, .shift])
        case .settings: KeyChord(",", .command)
        case .print: KeyChord("p", .command)
        case .attachment: KeyChord("u", [.command, .shift])
        case .outline: KeyChord("o", [.command, .option])
        case .links: KeyChord("b", [.command, .option])
        case .properties: KeyChord("i", [.command, .option])
        case .toggleSidebar: KeyChord("s", [.command, .control])
        }
    }

    /// Shortcuts that the system keeps for itself or that every text field answers; the app must not take them.
    public static let reserved: [KeyChord] = [
        KeyChord("c", .command), KeyChord("v", .command), KeyChord("x", .command), KeyChord("z", .command),
        KeyChord("z", [.command, .shift]), KeyChord("a", .command), KeyChord("f", .command),
        KeyChord("g", .command), KeyChord("h", .command), KeyChord("q", .command),
        KeyChord(" ", .command), KeyChord("tab", .command),
    ]
}

/// What the window knows when the menu is drawn: which shortcuts can do something now.
public struct TabletShortcutContext: Equatable, Sendable {
    public var hasNote: Bool
    public var canGoBack: Bool
    public var canGoForward: Bool
    public var hasDailyNotes: Bool
    /// How many windows of the app are open.
    public var windowCount: Int
    /// Whether the note column is wide enough for the editor and the preview next to each other.
    public var canSplit: Bool
    /// Whether the open note can be added to or removed from the favorites.
    public var canFavorite: Bool
    /// Whether the open note can go to the archive (it may still say why not).
    public var canArchive: Bool
    /// Whether protected notes are unlocked, so that there is something to lock.
    public var canLock: Bool
    /// Whether the open note can be printed, takes an attachment, has links and an outline, and has properties.
    public var canPrint: Bool
    public var canAttach: Bool
    public var hasLinks: Bool
    public var hasProperties: Bool
    /// Whether the column of the window is beside the note, so that it can be hidden.
    public var canHideColumn: Bool

    public init(
        hasNote: Bool = false, canGoBack: Bool = false, canGoForward: Bool = false, hasDailyNotes: Bool = false,
        windowCount: Int = 1, canSplit: Bool = false, canFavorite: Bool = false, canArchive: Bool = false,
        canLock: Bool = false, canPrint: Bool = false, canAttach: Bool = false, hasLinks: Bool = false,
        hasProperties: Bool = false, canHideColumn: Bool = false
    ) {
        self.hasNote = hasNote
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.hasDailyNotes = hasDailyNotes
        self.windowCount = windowCount
        self.canSplit = canSplit
        self.canFavorite = canFavorite
        self.canArchive = canArchive
        self.canLock = canLock
        self.canPrint = canPrint
        self.canAttach = canAttach
        self.hasLinks = hasLinks
        self.hasProperties = hasProperties
        self.canHideColumn = canHideColumn
    }

    public func isEnabled(_ shortcut: TabletShortcut) -> Bool {
        switch shortcut {
        case .newNote, .newWindow, .quickOpen, .search, .openVault, .agent, .settings: true
        case .print: canPrint
        case .attachment: canAttach
        case .outline, .links: hasLinks
        case .properties: hasProperties
        case .toggleSidebar: canHideColumn
        case .favorite: canFavorite
        case .archive: canArchive
        case .lockAll: canLock
        case .openNoteInNewWindow, .editorPreview: hasNote
        case .sideBySide: hasNote && canSplit
        case .closeWindow: windowCount > 1
        case .back: canGoBack
        case .forward: canGoForward
        case .today, .previousDay, .nextDay: hasDailyNotes
        }
    }
}

/// What the note column shows (docs/09, "iPad"): the editor and the preview next to each other only where there is
/// room, otherwise the two are switched.
public enum NoteLayoutPolicy {
    /// The narrowest note column in which the two halves can still be read (the same limit as `NoteWorkspace`).
    public static let minimumSplitWidth: CGFloat = 640

    /// Whether "side by side" is offered: the window has the regular width (not Slide Over or a narrow split) and, once
    /// the column is measured, enough room in it. An unmeasured column (`nil`) is judged by the window alone.
    public static func canSplit(isRegularWidth: Bool, columnWidth: CGFloat?) -> Bool {
        guard isRegularWidth else { return false }
        guard let columnWidth else { return true }
        return columnWidth >= minimumSplitWidth
    }

    public static func availableModes(isRegularWidth: Bool, columnWidth: CGFloat?) -> [ViewMode] {
        canSplit(isRegularWidth: isRegularWidth, columnWidth: columnWidth)
            ? ViewMode.allCases : [.editor, .preview]
    }

    /// The mode on screen: the chosen one, or the editor when the chosen one does not fit. The choice itself is not
    /// changed, so the window that is made wide again shows "side by side" again.
    public static func shown(_ chosen: ViewMode, isRegularWidth: Bool, columnWidth: CGFloat?) -> ViewMode {
        availableModes(isRegularWidth: isRegularWidth, columnWidth: columnWidth).contains(chosen) ? chosen : .editor
    }

    /// ⌘E on the iPad: editor ↔ preview, from the mode that is on screen.
    public static func toggledEditorPreview(from shown: ViewMode) -> ViewMode { shown.toggled }

    /// ⇧⌘E on the iPad: side by side ↔ editor; where there is no room it changes nothing.
    public static func toggledSplit(from shown: ViewMode, canSplit: Bool) -> ViewMode {
        canSplit ? shown.splitToggled : shown
    }
}

import Foundation

/// The sections of the left panel that show something the middle column can show too (docs/09): the tree of
/// files, the views of tasks, the saved views and the journals. The other sections (favorites, tags) have no content of their
/// own in the middle, so they are never a target.
public enum SidebarArea: Hashable, Sendable {
    case files
    case tasks
    case views
    case journals
}

/// What the middle column shows, as far as the left panel cares.
public enum ActiveContent: Hashable, Sendable {
    /// Nothing (no tab, an empty tab).
    case none
    /// A note, or a diagram source (a file of the tree).
    case note
    /// An attachment (a file of the tree).
    case attachment
    /// A view of tasks (Today, By Area…).
    case taskView
    /// A saved or new view of the vault; `showsTasks` when it is over tasks (a board of tasks, a calendar).
    case view(showsTasks: Bool)
    /// The page of a journal.
    case journal

    /// The section of the panel that belongs to the content. `current` is the section the panel shows now (`nil`
    /// when it shows one that is not an area): a view over tasks stays in Tasks when the panel is there, otherwise
    /// it goes to Views. `nil` means the panel stays as it is.
    public func area(current: SidebarArea?) -> SidebarArea? {
        switch self {
        case .none: nil
        case .note, .attachment: .files
        case .taskView: .tasks
        case .journal: .journals
        case .view(let showsTasks): showsTasks && current == .tasks ? .tasks : .views
        }
    }
}

/// Which section the left panel shows for the content in the middle (docs/09, #488): the panel follows the
/// content. A content opened from the panel itself (a click on a task, a search result, a tag) does not move the
/// panel, so that the user can go on with the next item; the panel follows at the next change of the tab or at a
/// click into the content.
///
/// Pure state, so that the rules are testable; the window tells it what happened and applies the answer. It never
/// opens a hidden panel: only the section changes (`SidebarLayout.follow`).
public struct SidebarFollow: Equatable, Sendable {
    /// How long after a click or a key in the panel a change of the content counts as opened from the panel.
    public static let panelGrace: TimeInterval = 0.6

    private var lastPanelUse: Date?
    private var searchFromPanel = false

    public init() {}

    /// The panel starts a search of the vault (a tag clicked in it): what the search opens belongs to the panel.
    public mutating func searchStartedFromPanel() {
        searchFromPanel = true
    }

    /// The search of the vault opened or closed. Only a search that the panel started counts as use of the panel;
    /// one opened from the ribbon, the keyboard or the palette does not, so that a note opened from its results
    /// moves the panel to the files (#957). `isOpen` is whether the search is open after the change.
    public mutating func searchOverlayChanged(isOpen: Bool, at time: Date) {
        if searchFromPanel { panelUsed(at: time) }
        if !isOpen { searchFromPanel = false }
    }

    /// The user clicked or typed in the panel.
    public mutating func panelUsed(at time: Date) {
        lastPanelUse = time
    }

    /// The content in the middle changed (another tab, another note). The section to show, or `nil` to keep the
    /// panel: the content came from the panel, or has no section.
    public func areaAfterContentChange(
        _ content: ActiveContent, current: SidebarArea?, at time: Date
    ) -> SidebarArea? {
        if let lastPanelUse, time.timeIntervalSince(lastPanelUse) <= Self.panelGrace { return nil }
        return content.area(current: current)
    }

    /// The user clicked into the content: the panel shows its section, also after something opened from the panel.
    public func areaAfterContentClick(_ content: ActiveContent, current: SidebarArea?) -> SidebarArea? {
        content.area(current: current)
    }
}

/// What a click or a key of the main window belongs to, for `SidebarFollow` (#488).
public enum PanelHit: Equatable, Sendable {
    /// The click or the key is in the left panel: what opens next comes from it.
    case panel
    /// The click is into the content of the middle column: the user works with the content.
    case content
    /// Anything else (the tab bar, an open overlay, the ribbon): no reason to follow the content now.
    case other

    /// Classifies a point of the window. The panel is `nil` while it is hidden and its layer is closed; the
    /// tab bar belongs to the content column but activates the tab itself, so the content is followed after
    /// that; an active overlay (the search, the palette) covers the content, so its clicks are not content clicks.
    public static func classify(
        _ point: CGPoint, panel: CGRect?, content: CGRect?, excluded: [CGRect], overlayActive: Bool
    ) -> PanelHit {
        if let panel, panel.contains(point) { return .panel }
        guard !overlayActive, let content, content.contains(point) else { return .other }
        return excluded.contains { $0.contains(point) } ? .other : .content
    }
}

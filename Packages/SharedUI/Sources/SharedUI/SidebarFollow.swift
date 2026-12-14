import Foundation

/// The sections of the left panel that show something the middle column can show too (docs/09): the tree of
/// files, the views of tasks and the saved views. The other sections (favorites, tags) have no content of their
/// own in the middle, so they are never a target.
public enum SidebarArea: Hashable, Sendable {
    case files
    case tasks
    case views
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

    /// The section of the panel that belongs to the content. `current` is the section the panel shows now (`nil`
    /// when it shows one that is not an area): a view over tasks stays in Tasks when the panel is there, otherwise
    /// it goes to Views. `nil` means the panel stays as it is.
    public func area(current: SidebarArea?) -> SidebarArea? {
        switch self {
        case .none: nil
        case .note, .attachment: .files
        case .taskView: .tasks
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

    public init() {}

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

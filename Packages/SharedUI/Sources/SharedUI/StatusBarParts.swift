import CoreGraphics
import ThemeKit

/// The three parts of the status bar of the Mac (docs/09), the same in every theme.
public enum StatusBarPart: CaseIterable, Sendable {
    /// Synchronization, the index and Git: under the left panel.
    case vault
    /// What is open: under the middle of the window.
    case content
    /// The agent: under the right panel.
    case agent
}

/// The widths of the window parts over the status bar. A hidden panel has none, and a panel shown only as a layer
/// over the note counts as hidden, so the bar does not jump when the layer opens.
public struct StatusBarPanels: Equatable, Sendable {
    /// The room under the ribbon stays empty; none where the ribbon reaches the bottom and the bar starts beside it.
    public let ribbon: CGFloat
    public let sidebar: CGFloat?
    public let inspector: CGFloat?

    public init(
        look: ThemeStyle.StatusBar = .full, ribbon: CGFloat, sidebar: CGFloat?, inspector: CGFloat?
    ) {
        self.ribbon = look.ribbonReachesBottom ? 0 : ribbon
        self.sidebar = sidebar
        self.inspector = inspector
    }

    /// The parts in the middle, from the left: the one of a hidden panel moves there.
    public var center: [StatusBarPart] {
        (sidebar == nil ? [.vault] : []) + [.content] + (inspector == nil ? [.agent] : [])
    }
}

/// What may leave the status bar when there is no room for it, in the order it leaves (docs/09). One order serves
/// every part, so it also holds for parts that share the middle. What is not here never leaves.
public enum StatusBarItem: Int, CaseIterable, Sendable {
    /// When the limit of the agent renews (the tooltip still says it).
    case limitReset
    case cursor
    case indexingProblems
    case gitChanges
    case attachmentDates
    case tagsWithTasks
    case taggedNotes
    case mostUsedTag
    case tags
    /// The done tasks, also the hidden ones of a calendar.
    case doneTasks
    /// The tasks with a high priority, or in progress on a board.
    case notableTasks
    case filter
    case todayTasks
    case gitBranch
    case limitRefresh
    case limitWindow
    case attachmentDetails
    /// The word of the backlinks; the icon and the number stay.
    case backlinksText
    case backlinks
    case attachmentUsage
    case undatedTasks
    /// The open tasks, or the total of a board or a month.
    case openTasks
    /// The text of a synchronization without a problem; the icon stays.
    case syncText
    case format
    case limitContext
    case indexingBar
    /// The text of the running index; the spinner with its tooltip stays.
    case indexingText
    /// The word of the Git conflicts; the icon and the number stay.
    case gitConflictsText
    /// The text of a problem of synchronization leaves only next to an error of the index.
    case syncProblemText
    /// The spinner of the index and the Git conflicts leave only next to a problem of synchronization, whose text has
    /// to stay whole in the narrowest panel.
    case indexingSpinner
    case gitConflicts
    /// The number of words leaves only next to the badge "Not saved".
    case words
}

/// What has left the bar to make the rest fit.
public struct StatusBarFit: Hashable, Sendable {
    private let gone: Set<StatusBarItem>

    /// Everything has room.
    public static let whole = StatusBarFit(gone: [])

    public func shows(_ item: StatusBarItem) -> Bool { !gone.contains(item) }

    /// Everything, then always one item less, until only what never leaves is left.
    public static func steps(for items: [StatusBarItem]) -> [StatusBarFit] {
        var gone: Set<StatusBarItem> = []
        let order = Set(items).sorted { $0.rawValue < $1.rawValue }
        return [.whole]
            + order.map { item in
                gone.insert(item)
                return StatusBarFit(gone: gone)
            }
    }
}

extension SyncIndicator {
    /// The bar shows it as a badge with its whole text.
    public var isProblem: Bool {
        switch self {
        case .off, .synced, .syncing: false
        case .error, .conflicts, .incomplete: true
        }
    }
}

extension AttachmentFacts {
    /// The facts the status bar has room for.
    public func fitting(_ fit: StatusBarFit) -> AttachmentFacts {
        var facts = self
        if !fit.shows(.attachmentDates) {
            facts.modified = nil
            facts.taken = nil
        }
        if !fit.shows(.attachmentDetails) {
            facts.pixelWidth = nil
            facts.pixelHeight = nil
            facts.pages = nil
            facts.lines = nil
            facts.byteCount = nil
        }
        return facts
    }
}

extension AgentQuotaSummary {
    /// The limits the status bar has room for.
    public func fitting(_ fit: StatusBarFit) -> AgentQuotaSummary {
        var summary = self
        if !fit.shows(.limitReset) {
            for index in summary.windows.indices { summary.windows[index].resetsAt = nil }
        }
        if !fit.shows(.limitWindow) { summary.windows = [] }
        if !fit.shows(.limitContext) { summary.contextPercent = nil }
        return summary
    }
}

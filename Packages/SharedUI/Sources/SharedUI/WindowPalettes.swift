import SwiftUI
import ThemeKit

/// What the middle column shows under the bar of the note (docs/09). It decides which palette the tab and the bar
/// above the content use.
public enum ColumnContent: Equatable, Sendable {
    /// A note, a diagram file or a note that is locked or loading: drawn on the note surface.
    case note
    /// A view of tasks (Today, By Area, …): its list has the background of the note surface.
    case tasks
    /// A saved view (table, Kanban, calendar): drawn on the note surface like a note and a list of tasks (#897).
    case view
    /// An attachment: it follows the appearance of the app.
    case attachment

    /// Whether the content is drawn in the colors of the note surface (the page) and not in those of the window.
    public var isOnPage: Bool {
        switch self {
        case .note, .tasks, .view: true
        case .attachment: false
        }
    }
}

/// The two palettes of a window: the one of the frame (the appearance of the app) and the one of the page (the
/// note surface, ``NoteSurface``). They are the same unless the user chose another appearance for the surface
/// (a dark window with a light page), then the parts that belong to the page must not stay in the colors of the
/// frame (docs/09, "Plocha poznámky").
public struct WindowPalettes: Equatable, Sendable {
    /// The parts of the window whose palette is decided here.
    public enum Part: Equatable, Sendable {
        /// Bars, sidebar, the inactive tabs: the frame.
        case frame
        /// The active tab: one sheet with the content under it, unless the theme draws it on the bar (`style.tab`).
        case activeTab(ColumnContent)
        /// The bar of the note (breadcrumbs, the mode switch).
        case noteBar(ColumnContent)
        /// A list of tasks.
        case taskList
        /// A saved view (table, Kanban, calendar): the background, the texts, the cards and the grid.
        case viewPanel
        /// A part of the status bar in the look `panels`: the colors of the panel over it.
        case statusBarPart(StatusBarPart, ColumnContent)
    }

    public var frame: ThemePalette
    public var page: ThemePalette

    public init(frame: ThemePalette, page: ThemePalette) {
        self.frame = frame
        self.page = page
    }

    /// `app` is the theme of the window, `surface` the one of the note surface.
    public init(app: ActiveTheme, surface: ActiveTheme) {
        self.init(frame: ThemePalette(app), page: ThemePalette(surface))
    }

    /// The palette (colors of the background, texts, icons and chips) for `part`.
    public func palette(for part: Part) -> ThemePalette {
        switch part {
        case .frame: frame
        case .taskList, .viewPanel: page
        case .activeTab(let content):
            switch frame.style.tab {
            case .sheet: (content.isOnPage ? page : frame).scoped(to: .activeTab, over: frame)
            // Not a sheet with the content: the tab lies on the bar.
            case .underline: frame.scoped(to: .tabBar)
            case .pill: frame.tabPill()
            }
        case .noteBar(let content): (content.isOnPage ? page : frame).scoped(to: .noteBar, over: frame)
        case .statusBarPart(.content, let content): palette(for: .noteBar(content)).forStatusBar(.content)
        case .statusBarPart(let part, _): frame.scoped(to: part.area).forStatusBar(part)
        }
    }
}

extension EnvironmentValues {
    /// The palettes of the window (set by the app from the active theme and the note surface).
    @Entry public var windowPalettes = WindowPalettes(frame: .fallback, page: .fallback)
}

extension VaultSession {
    /// What the middle column shows now (decides the palette of the active tab and of the bar of the note).
    public var columnContent: ColumnContent {
        if taskView != nil { return .tasks }
        if openView != nil { return .view }
        if openAttachmentPath != nil { return .attachment }
        return .note
    }
}

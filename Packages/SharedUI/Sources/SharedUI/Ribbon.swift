import CoreGraphics
import Foundation
import ThemeKit

// The ribbon with the icons at the left edge (docs/09, #1230), as far as the Mac and the iPad (#1229) share it: the
// choice between icons with labels and icons only, the names of the items and the measures that follow the choice.

/// The setting "Show labels in the sidebar ribbon". It belongs to the device (`UserDefaults`), not to the vault.
public enum RibbonLabels {
    public static let storageKey = "ribbonShowsLabels"
    /// The labels are on until the user turns them off, also after an update.
    public static let shownByDefault = true

    public static func isShown(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: storageKey) as? Bool ?? shownByDefault
    }

    /// The name of the setting, in the settings and in the context menu of the ribbon.
    public static var title: String { String(localized: "Show labels in the sidebar ribbon") }
}

/// An item of the ribbon. The lock and the light/dark switch are named by what a click does.
public enum RibbonItem: String, CaseIterable, Sendable {
    case home
    case files
    case favorites
    case recent
    case search
    case tasks
    case views
    case dailyNote
    case journals
    case tags
    case lockAll
    case unlockAll
    case lightAppearance
    case darkAppearance
    case settings

    /// The short name under the icon: one line. VoiceOver and the tooltip have the full names.
    public var label: String {
        switch self {
        case .home: String(localized: "ribbon.label.home", defaultValue: "Home")
        case .files: String(localized: "ribbon.label.files", defaultValue: "Files")
        case .favorites: String(localized: "ribbon.label.favorites", defaultValue: "Favorites")
        case .recent: String(localized: "ribbon.label.recent", defaultValue: "Recent")
        case .search: String(localized: "ribbon.label.search", defaultValue: "Search")
        case .tasks: String(localized: "ribbon.label.tasks", defaultValue: "Tasks")
        case .views: String(localized: "ribbon.label.views", defaultValue: "Views")
        case .dailyNote: String(localized: "ribbon.label.dailyNote", defaultValue: "Today")
        case .journals: String(localized: "ribbon.label.journals", defaultValue: "Journals")
        case .tags: String(localized: "ribbon.label.tags", defaultValue: "Tags")
        case .lockAll: String(localized: "ribbon.label.lockAll", defaultValue: "Lock")
        case .unlockAll: String(localized: "ribbon.label.unlockAll", defaultValue: "Unlock")
        case .lightAppearance: String(localized: "ribbon.label.lightAppearance", defaultValue: "Light")
        case .darkAppearance: String(localized: "ribbon.label.darkAppearance", defaultValue: "Dark")
        case .settings: String(localized: "ribbon.label.settings", defaultValue: "Settings")
        }
    }

    /// The key of ``label`` in the string catalog of an app.
    public var labelKey: String { "ribbon.label.\(rawValue)" }
}

/// The measures of the window that follow the width of the ribbon (the Mac), with what the theme sets for it
/// (`style.ribbon` and `style.toolbar.from`, docs/14). The measures of the theme hold while the labels are shown.
public struct RibbonMetrics: Equatable, Sendable {
    public let showsLabels: Bool
    private let style: ThemeStyle
    private let isFullScreen: Bool

    /// - Parameter style: the one of the theme of the window. It has no default, so that no part of the window lays
    ///   itself out for another width than the ribbon has.
    /// - Parameter isFullScreen: the window has no traffic lights then.
    public init(showsLabels: Bool, style: ThemeStyle, isFullScreen: Bool = false) {
        self.showsLabels = showsLabels
        self.style = style
        self.isFullScreen = isFullScreen
    }

    /// The width does not depend on the language: the labels of both fit.
    public var width: CGFloat { showsLabels ? style.ribbon.width : Self.iconWidth }

    public static let iconWidth: CGFloat = 40

    // MARK: An item

    /// The size of the icon and of the font of the label.
    public var iconSize: CGFloat { showsLabels ? style.ribbon.iconSize : ThemeStyle.standard.ribbon.iconSize }
    public var labelSize: CGFloat { style.ribbon.labelSize }
    /// How much a long label may shrink: to 8 pt, whatever its size is.
    public var labelMinimumScale: CGFloat { 8 / labelSize }
    /// The margin of an item with a label to each edge of the ribbon: a wider ribbon leaves more around the tile.
    public var labelInset: CGFloat { min(5, 2 + ((width - 64) / 8).rounded(.down)) }
    /// The tile of an item; one with a label grows with the icon and the label.
    public var itemSize: CGSize {
        guard showsLabels else { return CGSize(width: 30, height: 30) }
        let standard = ThemeStyle.standard.ribbon
        let growth = iconSize - standard.iconSize + labelSize - standard.labelSize
        return CGSize(width: width - 2 * labelInset, height: 40 + growth.rounded(.down))
    }
    /// How the section shown in the panel is marked. `plain` is a color and the weight of the label; without labels
    /// only the color would be left, so the item keeps its tile.
    public var item: ThemeStyle.RibbonItem {
        !showsLabels && style.ribbon.item == .plain ? .tile : style.ribbon.item
    }
    public static let stripeWidth: CGFloat = 3
    /// The space between the tile of an item and each edge of the ribbon, with labels and without them.
    public var tileInset: CGFloat { (width - itemSize.width) / 2 }

    // MARK: The window

    /// The room the traffic lights need over the ribbon: they end at 72 pt, with the margin of the left side again.
    public static let trafficLightsWidth: CGFloat = 90

    /// The ribbon runs to the top of the window, under the traffic lights, and the top bar starts beside it
    /// (`toolbar.from: sidebar`). A ribbon too narrow for the traffic lights keeps the bar over it.
    public var runsToTop: Bool {
        style.toolbarStart == .sidebar && (isFullScreen || width >= Self.trafficLightsWidth)
    }

    /// Where the traffic lights and the space after them end, from the left edge of the window: before the icons of
    /// the header of the left panel, and before the tabs while the panel is hidden.
    private static let headerContentStart: CGFloat = 78
    private static let tabsStart: CGFloat = 84
    /// The horizontal padding of the header of the left panel.
    public static let headerPadding: CGFloat = 8

    /// The space before the icons in the header of the left panel, inside its padding.
    public var sidebarHeaderLeading: CGFloat { max(0, Self.headerContentStart - width - Self.headerPadding) }

    /// The space before the tabs while the traffic lights reach over the middle column.
    public var tabBarLeading: CGFloat { isFullScreen ? 8 : max(8, Self.tabsStart - width) }

    /// The smallest width of the window: the columns keep their room next to a wider ribbon.
    public var windowMinWidth: CGFloat { 760 + width - Self.iconWidth }
}

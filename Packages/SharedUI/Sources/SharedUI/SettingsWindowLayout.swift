import CoreGraphics

/// Numbers of the window layout shared by the app and the tests: where the main window places its three window
/// buttons (`WindowChrome`) and the gap above the content of the Settings window (docs/09). The Settings window has
/// the system title bar (#896), so it has no numbers of a title of its own.
public enum SettingsWindowLayout {
    /// The left edge of the close button and the distance of the buttons' left edges.
    public static let buttonsLeading: CGFloat = 18
    public static let buttonsPitch: CGFloat = 20
    /// The space above the list and the pane of the Settings window, below the title bar.
    public static let paneTopInset: CGFloat = 16
    /// How far the color of the list goes over the top edge of the content (`settingsColumn`): more than any title bar
    /// is high, the window cuts the rest.
    public static let columnOverhang: CGFloat = 100

    // The list of sections on the left (`SettingsView.sectionList`): a row is a 13 pt label with 6 pt above and
    // below, a group title a 11 pt label with 2 pt below, rows and the title are 2 pt apart, groups 16 pt, the
    // list ends with 10 pt.
    public static let sectionRowHeight: CGFloat = 28
    public static let groupTitleHeight: CGFloat = 16
    public static let groupItemSpacing: CGFloat = 2
    public static let groupSpacing: CGFloat = 16
    public static let listBottomInset: CGFloat = 10
    /// The title bar of the window above its content (the content starts below it); only for the cap by the screen.
    public static let titleBarAllowance: CGFloat = 32

    /// The height of the content of the window in which the whole list fits without scrolling. `groupSizes` is the
    /// number of sections of each group, so a new section or group makes the window higher by itself.
    public static func listHeight(groupSizes: [Int]) -> CGFloat {
        let groups = groupSizes.reduce(CGFloat(0)) { sum, count in
            let rows = CGFloat(count) * sectionRowHeight
            let gaps = CGFloat(count) * groupItemSpacing  // the title and `count` rows: `count` gaps
            return sum + groupTitleHeight + rows + gaps
        }
        let between = CGFloat(max(groupSizes.count - 1, 0)) * groupSpacing
        return paneTopInset + groups + between + listBottomInset
    }

    /// The default content height: the whole list, but not below `minHeight` and not above what the visible part
    /// of the screen (no Dock, no menu bar) leaves for the content of a window; on a small screen the list scrolls.
    public static func defaultHeight(groupSizes: [Int], minHeight: CGFloat, visibleScreenHeight: CGFloat?) -> CGFloat {
        let wanted = max(listHeight(groupSizes: groupSizes), minHeight)
        guard let visibleScreenHeight else { return wanted }
        return max(min(wanted, visibleScreenHeight - titleBarAllowance), minHeight)
    }

    /// The content height to open the window with: a saved one smaller than the default (the list would scroll)
    /// grows to it, a larger one stays.
    public static func openingHeight(saved: CGFloat, default defaultHeight: CGFloat) -> CGFloat {
        max(saved, defaultHeight)
    }
}

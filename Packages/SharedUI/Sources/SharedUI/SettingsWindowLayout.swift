import CoreGraphics

/// Where the title of the Settings window is (docs/09): in the top row of the list on the left, in the line of the
/// three window buttons, right behind them. The pane on the right has no title. The numbers are shared by the app
/// (which places the buttons and the title with them) and by the tests.
public enum SettingsWindowLayout {
    /// Height of the top row of the list; the window buttons are centred in it.
    public static let barHeight: CGFloat = 52
    /// The left edge of the close button, the distance of the buttons' left edges and the diameter of one.
    public static let buttonsLeading: CGFloat = 18
    public static let buttonsPitch: CGFloat = 20
    public static let buttonDiameter: CGFloat = 14
    /// The gap between the zoom (green) button and the title.
    public static let titleGap: CGFloat = 14
    /// The size of the title, as the title of a window (semibold).
    public static let titleSize: CGFloat = 16
    /// The space above the pane on the right (the gap between sections); it drags the window.
    public static let paneTopInset: CGFloat = 16

    /// The right edge of the zoom button.
    public static var buttonsTrailing: CGFloat { buttonsLeading + 2 * buttonsPitch + buttonDiameter }
    /// The left edge of the title.
    public static var titleLeading: CGFloat { buttonsTrailing + titleGap }
    /// The vertical middle of the buttons, and so of the title, measured from the top of the window.
    public static var middle: CGFloat { barHeight / 2 }
}

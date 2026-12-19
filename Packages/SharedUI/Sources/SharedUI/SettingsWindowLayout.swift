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
}

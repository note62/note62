import Foundation

/// The switches of the task badges in Settings › Tasks: the number on the Dock icon and the badge over the icon in
/// the menu bar on the Mac (#952), the number on the app icon on iPhone and iPad. They are independent of each other
/// and of the notifications; all are on until the user turns them off.
public enum TaskBadgeSettings {
    /// The key of the setting "Badge on the Dock icon" in `UserDefaults`.
    public static let dockKey = "taskBadgeDock"
    /// The key of the setting "Badge on the menu bar icon" in `UserDefaults`.
    public static let menuBarKey = "taskBadgeMenuBar"
    public static let dockByDefault = true
    public static let menuBarByDefault = true
    /// The key of the setting "Badge on the app icon" (iOS) in `UserDefaults`.
    public static let appIconKey = "taskBadgeAppIcon"
    public static let appIconByDefault = true

    /// The Dock badge setting as stored (`true` when nothing is stored yet).
    public static func isDockEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: dockKey) as? Bool ?? dockByDefault
    }

    /// The menu bar badge setting as stored (`true` when nothing is stored yet).
    public static func isMenuBarEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: menuBarKey) as? Bool ?? menuBarByDefault
    }

    /// The app icon badge setting as stored (`true` when nothing is stored yet).
    public static func isAppIconEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: appIconKey) as? Bool ?? appIconByDefault
    }
}

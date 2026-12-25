import Foundation

/// What the removed Dock tile plug-in (#934, #1277) left in the preferences of the app. A plug-in of an older version
/// may still be loaded in the Dock after an update: without the values it shows the icon of the bundle again, once it
/// gets `changedNotification`.
public enum DockTileLeftovers {
    public static let keys = ["DockTileColor", "DockTileMotif", "DockTileMode"]
    /// The notification the old plug-in listens to; its object is the bundle identifier of the app.
    public static let changedNotification = "com.note62.dockTileChanged"

    /// Removes the values; `true` when there were any, so the plug-in is told only once.
    public static func remove(from defaults: UserDefaults) -> Bool {
        let stored = keys.filter { defaults.object(forKey: $0) != nil }
        for key in stored { defaults.removeObject(forKey: key) }
        return !stored.isEmpty
    }
}

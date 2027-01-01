// No imports beyond the standard library: the Dock tile plug-in (`Apps/Note62-DockTile`, #934) compiles this file
// together with `DockIconStyle.swift` on its own, without SharedUI and ThemeKit.

/// The Dock icon the user chose, as the Dock tile plug-in sees it after the app quit (#934). The app writes it as
/// plain strings into its own preferences domain (`UserDefaults.standard`) and posts `changedNotification`; the
/// plug-in, loaded by the Dock, reads the same domain through CFPreferences with the bundle identifier of the app.
/// Only the known colors, motifs, playful icons and modes count: a missing or unknown value (another version, a hand-edited file)
/// gives the default, so the plug-in never builds a name or a path from what is stored.
public struct DockTileChoice: Sendable, Equatable {
    /// The appearance mode of the app: the color that follows the mode uses it, "system" follows the system.
    public enum Mode: String, Sendable, CaseIterable {
        case system
        case light
        case dark
    }

    /// The color, or the name of the playful icon (#1715): one key, so no rest of an earlier choice can stay behind, and
    /// an older version reads the unknown color as the default icon.
    public static let colorKey = "DockTileColor"
    public static let motifKey = "DockTileMotif"
    public static let modeKey = "DockTileMode"
    /// The distributed notification the app posts after a change; its object is the bundle identifier of the app,
    /// so the plug-in of another copy (the direct and the development build) ignores it.
    public static let changedNotification = "com.note62.dockTileChanged"

    public var style: DockIconStyle
    public var mode: Mode

    public init(style: DockIconStyle = DockIconStyle(), mode: Mode = .system) {
        self.style = style
        self.mode = mode
    }

    /// The choice stored under the keys above; `read` gives the stored value of a key.
    public init(read: (String) -> Any?) {
        let mode = (read(Self.modeKey) as? String).flatMap(Mode.init(rawValue:)) ?? .system
        let stored = read(Self.colorKey) as? String
        if let playful = stored.flatMap(PlayfulIcon.init(rawValue:)) {
            self.init(style: DockIconStyle(playful: playful), mode: mode)
            return
        }
        let color = stored.flatMap(DockIconColor.init(rawValue:)) ?? .followMode
        let motif = (read(Self.motifKey) as? String).flatMap(IconMotif.init(rawValue:)) ?? .circle
        self.init(style: DockIconStyle(color: color, motif: motif), mode: mode)
    }

    /// The values to store, key by key.
    public var storedValues: [String: String] {
        [
            Self.colorKey: style.playful?.rawValue ?? style.color.rawValue, Self.motifKey: style.motif.rawValue,
            Self.modeKey: mode.rawValue,
        ]
    }

    /// The image set the tile shows while the system is dark (`systemIsDark`) or light, or `nil` for the default
    /// style: the tile then keeps the icon of the bundle, which follows the system by itself.
    public func imageName(systemIsDark: Bool) -> String? {
        guard style != DockIconStyle() else { return nil }
        let dark =
            switch mode {
            case .system: systemIsDark
            case .light: false
            case .dark: true
            }
        return style.imageName(for: dark ? .dark : .light)
    }
}

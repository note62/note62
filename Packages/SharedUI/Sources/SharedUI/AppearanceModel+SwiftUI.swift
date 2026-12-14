import SwiftUI
import ThemeKit

extension AppearanceModel {
    /// The theme of a window: the appearance and contrast SwiftUI reports (they already include a forced mode).
    public func active(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> ActiveTheme {
        active(system: scheme == .dark ? .dark : .light, increaseContrast: contrast == .increased)
    }

    /// The theme of the note surface (the editor and the preview) in a window with this scheme and contrast.
    public func surface(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> ActiveTheme {
        surface(system: scheme == .dark ? .dark : .light, increaseContrast: contrast == .increased)
    }

    /// `nil` follows the system.
    public var preferredColorScheme: ColorScheme? {
        switch settings.mode {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension ActiveTheme {
    /// The accent color for SwiftUI (`tint`).
    public var tint: Color { effectiveAccent.color }
}

extension ActiveTheme {
    /// The built-in theme in the light appearance, for views that are not under a theme yet.
    public static var fallback: ActiveTheme {
        ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:])
    }
}

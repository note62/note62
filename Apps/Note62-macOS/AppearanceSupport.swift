import AppKit
import SharedUI
import SwiftUI
import ThemeKit

/// Creates the appearance model of the app and finds the folders of the user themes.
@MainActor
enum AppearanceSetup {
    /// `Application Support/Note62/Themes`: the themes of this device (docs/14).
    static var deviceThemesFolder: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Note62", isDirectory: true)
            .appendingPathComponent("Themes", isDirectory: true)
    }

    /// `.note62/themes` in a vault.
    static func vaultThemesFolder(_ vaultRoot: URL) -> URL {
        vaultRoot.appendingPathComponent(".note62", isDirectory: true)
            .appendingPathComponent("themes", isDirectory: true)
    }

    static func makeModel() -> AppearanceModel {
        #if DEBUG
        // A run on a copy of a vault (screenshots, automation) must not touch the settings of the user, so
        // the choice lives in memory; `-N62Mode system|light|dark`, `-N62Theme <id>` and `-N62Accent <#hex>` set it.
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "N62OpenVault") != nil {
            let model = AppearanceModel(store: MemoryAppearanceStore())
            model.reloadUserThemes(applicationSupport: deviceThemesFolder, vault: nil)
            if let mode = defaults.string(forKey: "N62Mode").flatMap(AppearanceMode.init) { model.setMode(mode) }
            if let theme = defaults.string(forKey: "N62Theme") { model.selectEverywhere(theme: theme) }
            if let hex = defaults.string(forKey: "N62Accent") { model.setAccent(RGBA(hex: hex)) }
            return model
        }
        #endif
        let model = AppearanceModel(store: UserDefaultsAppearanceStore())
        model.reloadUserThemes(applicationSupport: deviceThemesFolder, vault: nil)
        return model
    }
}

extension AppearanceModel {
    /// The theme of a window: the appearance and contrast SwiftUI reports (they already include a forced mode).
    func active(_ scheme: ColorScheme, _ contrast: ColorSchemeContrast) -> ActiveTheme {
        active(system: scheme == .dark ? .dark : .light, increaseContrast: contrast == .increased)
    }

    /// `nil` follows the system.
    var preferredColorScheme: ColorScheme? {
        switch settings.mode {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

extension ActiveTheme {
    /// The accent color for SwiftUI (`tint`).
    var tint: Color { effectiveAccent.color }
}

extension AppearanceMode {
    var title: LocalizedStringKey {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

extension Color {
    /// The color in sRGB, `nil` when it has no components in that space.
    var rgba: RGBA? {
        guard let color = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return RGBA(
            red: Double(color.redComponent), green: Double(color.greenComponent), blue: Double(color.blueComponent),
            alpha: 1)
    }
}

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
        // the choice lives in memory; `-N62Mode system|light|dark`, `-N62Surface followApp|light|dark`, `-N62Theme <id>` and `-N62Accent <#hex>` set it.
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "N62OpenVault") != nil {
            let model = AppearanceModel(store: MemoryAppearanceStore())
            model.reloadUserThemes(applicationSupport: deviceThemesFolder, vault: nil)
            if let mode = defaults.string(forKey: "N62Mode").flatMap(AppearanceMode.init) { model.setMode(mode) }
            if let surface = defaults.string(forKey: "N62Surface").flatMap(NoteSurface.init) {
                model.setNoteSurface(surface)
            }
            if let theme = defaults.string(forKey: "N62Theme") { model.selectEverywhere(theme: theme) }
            if let hex = defaults.string(forKey: "N62Accent") { model.setAccent(RGBA(hex: hex)) }
            // `-N62Option boldFolders=0,dimFolders=Areas|Daily` sets the folder settings, any other id an option of the shown theme.
            if let list = defaults.string(forKey: "N62Option") {
                let theme = model.selectedTheme(for: .light)
                for pair in list.split(separator: ",") {
                    let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2, parts[0] == "boldFolders" {
                        model.setBoldFolders(parts[1] == "1")
                        continue
                    }
                    if parts.count == 2, parts[0] == "dimFolders" {
                        model.setDimFolders(parts[1].split(separator: "|").map(String.init))
                        continue
                    }
                    guard parts.count == 2, let option = theme.options.first(where: { $0.id == parts[0] }) else {
                        continue
                    }
                    let value: OptionValue
                    switch option.kind {
                    case .toggle: value = .bool(parts[1] == "1")
                    case .slider: value = .number(Double(parts[1]) ?? 0)
                    case .folders: value = .strings(parts[1].split(separator: "|").map(String.init))
                    default: value = .string(parts[1])
                    }
                    model.setOption(option.id, to: value, theme: theme)
                }
            }
            return model
        }
        #endif
        let model = AppearanceModel(store: UserDefaultsAppearanceStore())
        model.reloadUserThemes(applicationSupport: deviceThemesFolder, vault: nil)
        return model
    }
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

extension NoteSurface {
    var title: LocalizedStringKey {
        switch self {
        case .followApp: "Same as App"
        case .light: "Always Light"
        case .dark: "Always Dark"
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

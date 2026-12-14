import Foundation
import WebKit

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension PreviewController {
    /// Applies the app theme to the page (CSS variables `--n62-*`) and sets light or dark rendering (by default the
    /// `color-scheme` the theme CSS names, otherwise the system setting).
    public func setTheme(_ theme: PreviewTheme, colorScheme: PreviewColorScheme? = nil) {
        self.theme = theme
        self.colorScheme = colorScheme ?? theme.colorScheme ?? .system
        applyNativeAppearance()
        if isReady { applyTheme() }
    }

    /// The scrollers and the menu of the page follow the surface of the note, not the window around it.
    private func applyNativeAppearance() {
        #if os(macOS)
        switch colorScheme {
        case .system: webView.appearance = nil
        case .light: webView.appearance = NSAppearance(named: .aqua)
        case .dark: webView.appearance = NSAppearance(named: .darkAqua)
        }
        #else
        switch colorScheme {
        case .system: webView.overrideUserInterfaceStyle = .unspecified
        case .light: webView.overrideUserInterfaceStyle = .light
        case .dark: webView.overrideUserInterfaceStyle = .dark
        }
        #endif
    }

    func applyTheme() {
        var variables = theme.variables
        variables["--n62-content-top"] = "\(Int(contentTopInset))px"
        variables["--n62-font-size"] = "\(Int(fontSize.rounded()))px"
        let scheme = colorScheme.rawValue
        Task { [weak self] in
            _ = try? await self?.callJS(
                "window.note62.setThemeVariables(variables); window.note62.setTheme(scheme); return true",
                arguments: ["variables": variables, "scheme": scheme])
        }
    }
}

import Foundation

extension PreviewController {
    /// Applies the app theme to the page (CSS variables `--n62-*`) and sets light or dark rendering (by default the
    /// `color-scheme` the theme CSS names, otherwise the system setting).
    public func setTheme(_ theme: PreviewTheme, colorScheme: PreviewColorScheme? = nil) {
        self.theme = theme
        self.colorScheme = colorScheme ?? theme.colorScheme ?? .system
        if isReady { applyTheme() }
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

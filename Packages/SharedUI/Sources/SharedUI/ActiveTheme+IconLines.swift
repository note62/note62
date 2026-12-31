import SwiftUI
import ThemeKit

extension ActiveTheme {
    /// The lines of the icons of the theme; Increase Contrast keeps them at least as thick as the standard ones.
    public func iconLines(increaseContrast: Bool) -> IconLines {
        let lines: IconLines =
            switch theme.style.iconLines {
            case .thin: .thin
            case .standard: .standard
            case .bold: .bold
            }
        return lines.legible(increasedContrast: increaseContrast)
    }
}

extension View {
    /// The root of a window: the icons of the app get the lines of the theme the window shows. Every window shows the
    /// same one, so it does not matter which of them is open.
    public func appIconLines(of active: ActiveTheme, _ contrast: ColorSchemeContrast) -> some View {
        onChange(of: active.iconLines(increaseContrast: contrast == .increased), initial: true) { _, lines in
            CurrentIconLines.shared.set(lines)
        }
    }
}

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

    /// On iPhone and iPad the size follows the system and can change under an open note, which must not move the
    /// reader; the Mac keeps the scroll position of the page.
    #if os(iOS)
    static let followsSystemTextSize = true
    #else
    static let followsSystemTextSize = false
    #endif

    func fontSizeChanged() {
        applyTheme(keepingPlace: keepsPlaceOnResize)
    }

    func applyTheme(keepingPlace: Bool = false) {
        // The scroll that keeps the place is not the reader scrolling.
        if keepingPlace { scrollSuppressedUntil = Date().addingTimeInterval(Self.scrollEchoWindow) }
        var variables = theme.variables
        variables["--n62-content-top"] = "\(Int(contentTopInset))px"
        variables["--n62-font-size"] = "\(Int(fontSize.rounded()))px"
        let scheme = colorScheme.rawValue
        let custom = theme.customCSS
        Task { [weak self] in
            _ = try? await self?.callJS(
                """
                const place = keepingPlace && window.scrollY > 0 ? window.note62.firstVisibleLine() : null;
                window.note62.setThemeVariables(variables); window.note62.setTheme(scheme);
                if (typeof place === "number") window.note62.scrollToLine(place);
                \(Self.customStyleScript)
                return true
                """,
                arguments: [
                    "variables": variables, "scheme": scheme, "custom": custom, "keepingPlace": keepingPlace,
                ])
        }
    }

    /// The id of the `<style>` element that holds the custom CSS of the theme.
    nonisolated static let customStyleID = "n62-theme-css"

    /// Puts `custom` into a `<style>` element at the end of `<head>` (after the built-in stylesheet) and removes the
    /// element when there is none. The text is set as `textContent`, so it cannot close the element.
    nonisolated static let customStyleScript = """
        let style = document.head.querySelector('style#\(customStyleID)');
        if (custom) {
          if (!style) {
            style = document.createElement('style');
            style.id = '\(customStyleID)';
            document.head.appendChild(style);
          }
          if (style.textContent !== custom) style.textContent = custom;
        } else if (style) {
          style.remove();
        }
        """
}

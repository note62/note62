import CoreText
import Foundation

/// The fonts that ship with the app (SIL Open Font License, see docs/11-distribuce.md): JetBrains Mono for the
/// editor and Barlow Condensed for the logo. They are registered for this process only, so nothing is installed
/// on the system.
enum BundledFonts {
    static func register() {
        let urls = Bundle.main.urls(forResourcesWithExtension: "ttf", subdirectory: nil) ?? []
        guard !urls.isEmpty else { return }
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
    }
}

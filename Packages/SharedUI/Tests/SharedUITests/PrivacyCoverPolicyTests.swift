import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

@MainActor
@Suite struct PrivacyCoverPolicyTests {
    private func theme(_ theme: Theme, _ appearance: Appearance) -> ActiveTheme {
        ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:])
    }

    @Test func theCoverIsWhiteInEveryLightTheme() {
        for builtIn in Theme.builtIn where builtIn.supports(.light) {
            #expect(PrivacyCoverPolicy.background(theme(builtIn, .light)) == .white, "\(builtIn.id)")
        }
    }

    @Test func theCoverHasTheBackgroundOfADarkTheme() {
        for builtIn in Theme.builtIn where builtIn.supports(.dark) {
            let dark = theme(builtIn, .dark)
            #expect(PrivacyCoverPolicy.background(dark) == ThemePalette(dark).background, "\(builtIn.id)")
            #expect(PrivacyCoverPolicy.background(dark) != .white, "\(builtIn.id)")
        }
    }
}

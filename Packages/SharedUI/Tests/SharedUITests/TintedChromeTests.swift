import Testing
import ThemeKit

@testable import SharedUI

@Suite struct TintedChromeTests {
    private func palette(_ options: [String: OptionValue]) -> ThemePalette {
        ThemePalette(ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: options))
    }

    @Test func chromeIsTheTokenUntilTheOptionIsOn() {
        let plain = palette([:])
        #expect(palette(["tintedChrome": .bool(false), "chromeAmount": .number(0.3)]).chrome == plain.chrome)
    }

    @Test func tintChangesTheChromeAndStrengthMatters() {
        let plain = palette([:])
        let weak = palette(["tintedChrome": .bool(true), "chromeAmount": .number(0.05)])
        let strong = palette(["tintedChrome": .bool(true), "chromeAmount": .number(0.3)])
        #expect(weak.chrome != plain.chrome)
        #expect(strong.chrome != weak.chrome)
        // the editor background stays as it is
        #expect(strong.background == plain.background)
    }
}

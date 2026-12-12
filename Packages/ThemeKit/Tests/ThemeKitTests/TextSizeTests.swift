import Foundation
import Testing

@testable import ThemeKit

@Test func textSizeIsLimitedToItsRange() {
    #expect(TextSize.clamped(5) == 11)
    #expect(TextSize.clamped(99) == 20)
    #expect(TextSize.clamped(13.4) == 13)
    #expect(TextSize.clamped(.nan) == TextSize.default)
}

@Test func lineHeightMarginAndPreviewFollowTheSizeByRatios() {
    #expect(TextSize.default == 13)
    #expect(TextSize.lineHeight(for: 13) == 23)
    #expect(TextSize.horizontalMargin(for: 13) == 48)
    #expect(TextSize.previewPixels(for: 13) == 15)
    #expect(TextSize.previewPixels(for: 20) == 23)
    #expect(TextSize.lineHeight(for: 20) > TextSize.lineHeight(for: 11))
}

@Test func everyBuiltInOptionHasADescriptionInBothLanguages() {
    for builtIn in Theme.builtIn {
        for option in builtIn.options {
            for language in ["cs", "en"] {
                let text = option.hint?.resolved(languages: [language]) ?? "theme."
                #expect(!text.hasPrefix("theme."), "\(builtIn.id).\(option.id) \(language)")
            }
        }
    }
}

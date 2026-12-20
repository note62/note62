#if canImport(AppKit)
import Foundation
import Testing
import ThemeKit

@testable import EditorKit

/// The accent of the user is global: a pale one picked earlier must not make the links, wikilinks, headings and
/// callouts of the source view unreadable on a light page.
@MainActor
@Suite struct EditorAccentContrastTests {
    private static let pale = RGBA(hex: "#F3D9F5")!

    @Test func paleAccentKeepsEditorAccentTextReadable() {
        for theme in [Theme.note62, .paper, .highContrast] {
            for appearance in Appearance.allCases {
                let style = EditorStyle(theme: theme, appearance: appearance, accent: Self.pale)
                let background = style.tokens[.background]
                for token in [ColorToken.accent, .heading, .syntaxLink, .syntaxCallout, .cursor] {
                    let ratio = Contrast.ratio(style.tokens[token], background)
                    #expect(ratio >= Contrast.aaNormalText, "\(theme.id) \(appearance) \(token): \(ratio)")
                }
            }
        }
    }

    @Test func paperEditorLinkAndWikilinkUseTheReadableAccent() {
        let style = EditorStyle(theme: .paper, appearance: .light, accent: Self.pale)
        let link = style.tokens[.syntaxLink]
        #expect(Contrast.ratio(link, style.tokens[.background]) >= Contrast.aaNormalText)
        // wikilinks are drawn with the link role
        #expect(style.color(.syntaxLink) == link.platformColor)
    }

    @Test func readableAccentIsKeptAsChosen() {
        let blue = RGBA(hex: "#2563EB")!
        let style = EditorStyle(theme: .paper, appearance: .light, accent: blue)
        #expect(style.tokens[.accent] == blue)
    }
}
#endif

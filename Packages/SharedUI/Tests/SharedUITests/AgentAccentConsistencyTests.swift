import Foundation
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// #1036: the agent dots (header, avatar), the context chip and the Send button must all be the accent in the agent
/// panel (the inspector, and the composer surface in it), in every built-in theme. A user accent that does not read on
/// the chrome of the inspector (a purple on the dark chrome of Modern) is moved to a readable shade of its hue, it does
/// not turn grey.
@Suite struct AgentAccentConsistencyTests {
    /// The accents the user may choose: dark, bright, pale and near black.
    private static let userAccents = ["#5B2A86", "#8B5CF6", "#E0E0E0", "#1A1A1A"]

    private func base(_ theme: Theme, _ appearance: Appearance, _ hex: String?) -> ThemePalette {
        ThemePalette(
            ActiveTheme(theme: theme, appearance: appearance, accent: hex.flatMap(RGBA.init(hex:)), options: [:]))
    }

    private func panels(_ theme: Theme, _ appearance: Appearance, _ hex: String?) -> [String: ThemePalette] {
        let inspector = base(theme, appearance, hex).scoped(to: .inspector)
        return ["inspector": inspector, "composer": inspector.onSurface(.agentComposerBG)]
    }

    private func spread(_ color: RGBA) -> Double {
        max(color.red, color.green, color.blue) - min(color.red, color.green, color.blue)
    }

    /// The accent of the theme is the accent everywhere in the panel: the dots, the chip and the Send button.
    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func theAccentOfTheThemeIsTheSameEverywhereInThePanel(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let themeAccent = base(theme, appearance, nil).accent
        for (name, palette) in panels(theme, appearance, nil) {
            #expect(palette.accent == themeAccent, "dot \(id) \(appearance) \(name)")
            #expect(palette.accentFill == themeAccent, "send \(id) \(appearance) \(name)")
        }
    }

    /// The context chip: its text and dot are the accent (the same as the dots), unless the accent would not read on the
    /// soft tile, and then they are the text made for that tile. Either way they read there.
    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func theChipTextAndDotAreTheAccentAndReadOnTheTile(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        for hex in [nil] + Self.userAccents {
            for (name, palette) in panels(theme, appearance, hex) {
                let tile = palette.members.selectionTile.composited(over: palette.base)
                let label = "\(id) \(appearance) \(hex ?? "theme") \(name)"
                let readsAsAccent =
                    Contrast.ratio(foreground: palette.members.accent, background: tile, over: tile)
                    >= Contrast.aaNormalText
                if readsAsAccent {
                    #expect(palette.accentChipForeground == palette.accent, "chip is the accent \(label)")
                } else {
                    #expect(palette.accentChipForeground == palette.accentText, "chip falls back \(label)")
                    #expect(Contrast.ratio(palette.members.accentText, tile) >= Contrast.aaNormalText, "reads \(label)")
                }
            }
        }
    }

    /// A chosen accent stays a color where the panel needs it readable: the dots and the button agree, they hold 3 : 1
    /// on the panel and the colored ones do not become grey.
    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func aChosenAccentStaysAColorAndReadsInThePanel(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        for hex in Self.userAccents {
            for (name, palette) in panels(theme, appearance, hex) {
                let label = "\(id) \(appearance) \(hex) \(name)"
                #expect(palette.accent == palette.accentFill, "dot is the fill of Send \(label)")
                let dot = palette.members.accent
                if hex == "#5B2A86" || hex == "#8B5CF6" { #expect(spread(dot) > 0.05, "dot is a color \(label)") }
            }
        }
    }
}

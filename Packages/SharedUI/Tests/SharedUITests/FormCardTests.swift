import Foundation
import Testing

@testable import SharedUI
@testable import ThemeKit

/// The cards of the forms of the iPhone and the iPad (#1689).
@Suite struct FormCardTests {
    private func page(_ theme: Theme, _ appearance: Appearance, accent: RGBA? = nil) -> ThemePalette {
        ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: accent, options: [:]))
    }

    private func theme(_ tokens: String) throws -> Theme {
        let json = """
            {"schemaVersion": 2, "id": "test", "name": "Test", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {\(tokens)}}}
            """
        return try ThemeParser.parse(Data(json.utf8), base: .note62)
    }

    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func everythingReadsOnTheCards(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let form = page(theme, appearance)
        let card = form.formCard()
        #expect(card.fillRGBA == form.resolved[.chrome].composited(over: form.base) && card.pageRGBA == form.base)
        #expect(card.fillRGBA != card.pageRGBA)
        // The headings and the footers are between the cards, on the page, in the colors of the card. A row may also
        // draw with the palette of its form.
        for ground in [card.fillRGBA, card.pageRGBA] {
            for colors in [card.palette.members, form.members] {
                for text in [colors.text, colors.muted, colors.dangerText] {
                    #expect(Contrast.ratio(text, ground) >= Contrast.aaNormalText)
                }
            }
        }
        let members = card.palette.members
        for state in [members.warning, members.success] {
            #expect(Contrast.ratio(state, card.fillRGBA) >= Contrast.aaNormalText)
        }
        // The fill of a switch that is on, and the icons in the accent.
        for accent in [nil, RGBA(hex: "#FFD60A"), RGBA(hex: "#8E44AD")] {
            let own = page(theme, appearance, accent: accent).formCard()
            #expect(Contrast.ratio(own.palette.members.accent, own.fillRGBA) >= Contrast.aaLargeText)
        }
    }

    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func theEdgeStaysVisibleWithMoreContrast(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let card = page(theme, appearance).formCard(increasedContrast: true)
        for ground in [card.fillRGBA, card.pageRGBA] {
            #expect(Contrast.ratio(card.lineRGBA, ground) >= Contrast.aaLargeText)
        }
    }

    @Test func aDialogWithItsOwnColorHasCardsInAShadeOfIt() throws {
        let form = page(try theme(##""dialog": {"bg": "#E0F0FF"}"##), .light).onDialog()
        let card = form.formCard()
        #expect(card.pageRGBA.hex == "#E0F0FF" && card.fillRGBA != card.pageRGBA)
        #expect(card.fillRGBA == form.members.text.withAlpha(0.04).composited(over: form.base))
        #expect(Contrast.ratio(card.palette.members.muted, card.fillRGBA) >= Contrast.aaNormalText)
        // A sheet opened from a row is a dialog again, not a card.
        #expect(card.palette.onDialog().base == form.base)
        #expect(card.palette.formCard().fillRGBA == card.fillRGBA)
    }

    /// A theme may set bars on which its own texts do not read.
    @Test func theTextsGiveWayOnACardTheyDoNotReadOn() throws {
        let colors = """
            "chrome": "#808080", "textMuted": "#1F2329", "accent": "#10233F",
            "syntax": {"marker": "#1F2329"}
            """
        let card = page(try theme(colors), .light).formCard()
        #expect(card.fillRGBA.hex == "#808080")
        for text in [card.palette.members.text, card.palette.members.muted, card.palette.members.dangerText] {
            #expect(Contrast.ratio(text, card.fillRGBA) >= Contrast.aaNormalText)
        }
    }
}

import Testing
import ThemeKit

@testable import SharedUI

/// The colors of the "N overdue" badge of the status bar (#955) read on every bar.
@Suite("Odznak „po termínu“ ve stavovém řádku")
struct OverdueBadgeTests {
    private static let bars = ["#FFFFFF", "#F6F7F9", "#2F5DA8", "#20437C", "#000000", "#777777", "#D6E4F7", "#3E3E3E"]

    private func check(_ bar: RGBA, _ label: String) {
        let colors = OverdueBadgeColors.resolve(bar: bar)
        if let fill = colors.fill {
            #expect(Contrast.ratio(colors.text, fill) >= Contrast.aaNormalText, "\(label)")
        } else {
            #expect(Contrast.ratio(colors.text, bar) >= Contrast.aaLargeText, "\(label)")
        }
        // The text is red, never the white that the palette of the bar falls back to.
        #expect(colors.text.red > colors.text.blue, "\(label)")
    }

    @Test("Na každém pruhu čte text buď na pruhu (3 : 1), nebo na výplni (4,5 : 1), a je červený")
    func theTextReadsOnEveryBar() throws {
        for hex in Self.bars { check(try #require(RGBA(hex: hex)), hex) }
    }

    @Test("Stavový řádek Moderního tématu ve světlém i tmavém vzhledu", arguments: Appearance.allCases)
    func theModernStatusBarIsReadable(appearance: Appearance) throws {
        let colors = try #require(Theme.studio.resolved(appearance))
        check(colors[.statusBarBG], "\(appearance)")
    }

    @Test("Na světlém pruhu je jen rámeček, na pruhu, kde červená nečte, i světle červená výplň")
    func theFillOnlyWhereTheRedDoesNotRead() throws {
        let light = OverdueBadgeColors.resolve(bar: try #require(RGBA(hex: "#FFFFFF")))
        #expect(light.fill == nil)
        #expect(light.outline.alpha > 0)
        let gray = OverdueBadgeColors.resolve(bar: try #require(RGBA(hex: "#777777")))
        #expect(gray.fill != nil)
    }
}

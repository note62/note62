import Testing
import ThemeKit

@testable import SharedUI

/// The colors of the "N overdue" badge of the status bar (#955) read on every bar.
@Suite("Odznak „po termínu“ ve stavovém řádku")
struct OverdueBadgeTests {
    private static let dangerText = RGBA(red8: 0xB2, green8: 0x38, blue8: 0x2A)
    private static let bars = ["#FFFFFF", "#F6F7F9", "#2F5DA8", "#20437C", "#000000", "#777777", "#D6E4F7", "#3E3E3E"]

    @Test("Na tmavě modrém pruhu má odznak světle červenou výplň a čitelný text")
    func aDarkBlueBarGetsAFillAndReadableText() throws {
        let bar = try #require(RGBA(hex: "#2F5DA8"))
        let colors = OverdueBadgeColors.resolve(bar: bar, dangerText: Self.dangerText)
        let fill = try #require(colors.fill)
        #expect(Contrast.ratio(colors.text, fill) >= Contrast.aaNormalText)
    }

    @Test("Na světlém pruhu zůstane červený text a odznak má jen světle červený rámeček")
    func aLightBarKeepsTheRedTextWithoutAFill() throws {
        let bar = try #require(RGBA(hex: "#FFFFFF"))
        let colors = OverdueBadgeColors.resolve(bar: bar, dangerText: Self.dangerText)
        #expect(colors.fill == nil)
        #expect(colors.text == Self.dangerText)
        #expect(colors.outline.alpha > 0)
    }

    @Test("Na každém pruhu čte text buď na pruhu (3 : 1), nebo na výplni (4,5 : 1)")
    func theTextReadsOnEveryBar() throws {
        for hex in Self.bars {
            let bar = try #require(RGBA(hex: hex))
            let colors = OverdueBadgeColors.resolve(bar: bar, dangerText: Self.dangerText)
            if let fill = colors.fill {
                #expect(Contrast.ratio(colors.text, fill) >= Contrast.aaNormalText, "\(hex)")
            } else {
                #expect(Contrast.ratio(colors.text, bar) >= Contrast.aaLargeText, "\(hex)")
            }
        }
    }
}

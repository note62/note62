import Foundation
import SwiftUI
import Testing
import VaultKit

@testable import SharedUI
@testable import ThemeKit

/// The prominent, overdue and state colors of a theme and the shapes of its buttons and chips (#1647). A theme that sets
/// none of them keeps the look the app had before; that is checked against the values written here once more.
@Suite("Prominent, overdue and state colors")
struct ProminentPaletteTests {
    private func palette(_ theme: Theme, _ appearance: Appearance, accent: RGBA? = nil) -> ThemePalette {
        ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: accent, options: [:]))
    }

    /// A theme of the app, which may have schema 2.
    private func theme(_ tokens: String, style: String = "", appearance: Appearance = .light) throws -> Theme {
        let name = appearance.rawValue
        let json = """
            {"schemaVersion": 2, "id": "test", "name": "Test", "version": "1.0.0", "appearances": ["\(name)"],
             "tokens": {"\(name)": {\(tokens)}}, "style": {\(style)}}
            """
        return try ThemeParser.parse(Data(json.utf8), base: .note62, latest: Theme.builtInSchemaVersion)
    }

    private func hex(_ text: String) -> RGBA {
        guard let color = RGBA(hex: text) else { preconditionFailure("not a color: \(text)") }
        return color
    }

    // MARK: - The five themes look as before

    @Test(arguments: Theme.ofSchemaOne.map(\.id), Appearance.allCases)
    func theBuiltInThemesKeepTheirLook(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let dark = appearance == .dark
        for accent in [nil, RGBA(hex: "#FFD60A")] {
            let page = palette(theme, appearance, accent: accent)
            #expect(page.members.danger == hex(dark ? "#F06A5C" : "#D94A38"))
            #expect(page.members.dangerText == hex(dark ? "#FF8A7A" : "#B2382A"))
            #expect(page.danger == page.members.danger.color && page.dangerText == page.members.dangerText.color)
            for area in [ThemePalette.Area.page] + ThemePalette.Area.allCases {
                let part = page.scoped(to: area)
                #expect(part.prominent == nil && part.newButton == nil && part.overdueChip == nil)
                #expect(part.overdue.fillRGBA == hex("#FFB4A8"))
                #expect(part.overdue.labelRGBA == hex("#8A1F14"))
                #expect(part.stateColors == .system)
                #expect(part.overdueBadge.radius == 5 && part.chipRadius(4) == 4)
                let buttons = AppButtonColors(part)
                #expect(buttons.accentFill == part.accentFill && buttons.onAccentFill == part.onAccentFill)
                #expect(buttons.soft == nil && buttons.border == part.border)
            }
            // The tints of the badges and banners, as they were mixed before the tokens.
            let tints: [(ThemePalette.Tint, String)] = [
                (.danger, dark ? "#F06A5C" : "#D94A38"), (.warning, dark ? "#F0A13A" : "#E8920E"),
                (.success, dark ? "#3DC878" : "#22A355"),
            ]
            for (tint, color) in tints {
                let expected = hex(color).withAlpha(tint.alpha).composited(over: page.base)
                #expect(page.tintColor(tint) == expected, "\(tint)")
            }
        }
    }

    /// The widgets of the five themes, against the colors they had before (#1652).
    @Test(arguments: Theme.ofSchemaOne.map(\.id), Appearance.allCases)
    func theWidgetsOfTheBuiltInThemesKeepTheirLook(id: String, appearance: Appearance) throws {
        let page = palette(try #require(Theme.builtIn.first { $0.id == id }), appearance)
        let colors = WidgetSnapshot.Colors(page)
        #expect(colors.overdueChip == nil)
        #expect(colors.overdue == (appearance == .dark ? "#FF8A7A" : "#B2382A"))
        #expect(RGBA(hex: colors.success ?? "") == page.members.success)
        #expect(RGBA(hex: colors.warning ?? "") == page.members.warning)
    }

    // MARK: - A theme that sets them

    @Test func theWidgetsGetTheStatesAndTheOverduePair() throws {
        let tokens =
            ##""background": "#FFFFFF", "overdue": {"bg": "#FFC98F", "fg": "#12302D"}, "##
            + ##""state": {"dangerText": "#7A1020", "warning": "#6B4A00", "success": "#0B5A3C"}"##
        let colors = WidgetSnapshot.Colors(palette(try theme(tokens), .light))
        #expect(colors.overdueChip == .init(fill: "#FFC98F", label: "#12302D"))
        #expect(colors.overdue == "#7A1020")
        #expect(colors.warning == "#6B4A00" && colors.success == "#0B5A3C")
        // A label that does not read on the fill is replaced before the widget gets it.
        let weak = ##""overdue": {"bg": "#202020", "fg": "#303030"}"##
        let chip = try #require(WidgetSnapshot.Colors(palette(try theme(weak), .light)).overdueChip)
        #expect(chip == .init(fill: "#202020", label: "#FFFFFF"))
    }

    @Test func theProminentColorIsInTheButtonsOnly() throws {
        let page = palette(try theme(##""prominent": {"bg": "#FFC98F", "fg": "#12302D"}"##), .light)
        let plain = palette(.note62, .light)
        let buttons = AppButtonColors(page)
        #expect(buttons.accentFill == hex("#FFC98F").color && buttons.onAccentFill == hex("#12302D").color)
        // Check boxes and selected rows stay with the accent.
        #expect(page.accentFill == plain.accentFill && page.onAccentFill == plain.onAccentFill)
        #expect(buttons.accent == plain.accent)
        // In every part of the window as well.
        #expect(AppButtonColors(page.scoped(to: .inspector)).accentFill == buttons.accentFill)
        // Filled new buttons are another choice of the theme.
        #expect(page.newButton == nil)
    }

    @Test func aLabelThatDoesNotReadIsReplaced() throws {
        let tokens =
            ##""prominent": {"bg": "#FFC98F", "fg": "#FFFFFF"}, "overdue": {"bg": "#202020", "fg": "#303030"}"##
        let page = palette(try theme(tokens), .light)
        for pair in [try #require(page.prominent), page.overdue, try #require(page.overdueChip)] {
            #expect(Contrast.ratio(pair.labelRGBA, pair.fillRGBA) >= Contrast.aaNormalText)
        }
        // Only the fill: the label is chosen for it.
        let fill = palette(try theme(##""prominent": {"bg": "#014E48"}"##), .light)
        #expect(try #require(fill.prominent).labelRGBA == .white)
    }

    @Test func aTranslucentFillIsMeasuredWhereItLies() throws {
        let tokens = ##""background": "#FFFFFF", "sidebar": {"bg": "#000000"}, "prominent": {"bg": "#80808020"}"##
        let page = palette(try theme(tokens), .light)
        for part in [page, page.scoped(to: .sidebar)] {
            let pair = try #require(part.prominent)
            #expect(pair.fillRGBA.alpha == 1)
            #expect(Contrast.ratio(pair.labelRGBA, pair.fillRGBA) >= Contrast.aaNormalText)
        }
        #expect(page.prominent != page.scoped(to: .sidebar).prominent)
    }

    @Test func theButtonOfANewNoteIsFilledWhenTheThemeSaysSo() throws {
        let filled = palette(try theme("", style: #""newButton": "filled""#), .light)
        // Without a prominent color of its own the button takes the accent.
        #expect(try #require(filled.newButton).fillRGBA == filled.members.accent)
        #expect(filled.prominent == nil)
        let orange = ##""prominent": {"bg": "#FFC98F"}"##
        let both = palette(try theme(orange, style: #""newButton": "filled""#), .light)
        #expect(both.scoped(to: .sidebar).newButton?.fillRGBA.hex == "#FFC98F")
    }

    @Test func softButtonsHaveAFillInPlaceOfTheOutline() throws {
        let soft = palette(try theme("", style: #""button": "soft""#), .light)
        #expect(AppButtonColors(soft).soft == soft.control)
        // The color of the theme, except in a part where the text does not read on it.
        let tokens = ##""control": {"bg": "#EEEEEE"}, "sidebar": {"bg": "#000000", "fg": "#FFFFFF"}"##
        let own = palette(try theme(tokens, style: #""button": "soft""#), .light)
        #expect(AppButtonColors(own).soft == hex("#EEEEEE").color)
        let sidebar = own.scoped(to: .sidebar)
        #expect(AppButtonColors(sidebar).soft == sidebar.control)
    }

    @Test func chipsMayBeCapsules() throws {
        let capsule = palette(try theme("", style: #""chips": "capsule""#), .light)
        #expect(capsule.chipRadius(4) >= 50 && capsule.overdueBadge.radius >= 50)
        #expect(capsule.scoped(to: .statusBar).chipRadius(4) >= 50)
    }

    @Test func theStateColorsOfTheThemeAreInTheTextAndInTheMarks() throws {
        let tokens =
            ##""state": {"danger": "#C02020", "dangerText": "#A82C1B", "success": "#075E57", "warning": "#7A3E00"}"##
        let page = palette(try theme(tokens), .light)
        #expect(page.members.danger.hex == "#C02020" && page.members.dangerText.hex == "#A82C1B")
        #expect(page.members.success.hex == "#075E57" && page.members.warning.hex == "#7A3E00")
        for (tint, color) in [(ThemePalette.Tint.danger, "#C02020"), (.success, "#075E57"), (.warning, "#7A3E00")] {
            let expected = hex(color).withAlpha(tint.alpha).composited(over: page.base)
            #expect(page.tintColor(tint) == expected, "\(tint)")
        }
    }

    /// The colors of a state that do not read in a part give way to the fixed ones and then to the text of the part.
    @Test func aStateColorThatDoesNotReadInAPartIsReplacedThere() throws {
        let tokens =
            ##""state": {"dangerText": "#A82C1B", "warning": "#7A3E00"}, "statusBar": {"bg": "#000000", "fg": "#FFFFFF"}"##
        let bar = palette(try theme(tokens), .light).scoped(to: .statusBar)
        for color in [bar.members.dangerText, bar.members.warning] {
            #expect(Contrast.ratio(color, bar.base) >= Contrast.aaNormalText)
        }
    }

    /// The texts and marks of a state are in the colors of the system until the theme sets them, and they follow the
    /// palette of the part.
    @Test func theStateColorsComeWithThePalette() throws {
        let tokens = ##""state": {"dangerText": "#A82C1B", "warning": "#7A3E00"}, "sidebar": {"bg": "#000000"}"##
        let page = palette(try theme(tokens), .light)
        #expect(page.stateColors.danger == hex("#A82C1B").color && page.stateColors.warning == hex("#7A3E00").color)
        #expect(page.stateColors.success == StateColors.system.success)
        #expect(page.scoped(to: .sidebar).stateColors.danger != page.stateColors.danger)

        var environment = EnvironmentValues()
        #expect(StateStyle.stateDanger.resolve(in: environment) == .red)
        environment.themePalette = page
        #expect(environment.stateColors == page.stateColors)
        #expect(StateStyle.stateDanger.resolve(in: environment) == hex("#A82C1B").color)
        #expect(StateStyle.stateDanger.opacity(0.1).resolve(in: environment) == hex("#A82C1B").color.opacity(0.1))
        #expect(StateColors(page.resolved).warning == hex("#7A3E00").color)
    }
}

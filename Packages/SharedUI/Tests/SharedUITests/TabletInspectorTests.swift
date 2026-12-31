import Foundation
import SwiftUI
import Testing

@testable import SharedUI
@testable import ThemeKit

/// The panel beside the note on the iPad in the colors `inspector.*` (#1682), and the active tab of the right panel.
@Suite struct TabletInspectorTests {
    private func palette(
        _ tokens: String, schema: Int = 2, _ appearance: Appearance = .light
    ) throws -> ThemePalette {
        let name = appearance.rawValue
        let json = """
            {"schemaVersion": \(schema), "id": "test", "name": "Test", "version": "1.0.0", "appearances": ["\(name)"],
             "tokens": {"\(name)": {\(tokens)}}}
            """
        let theme = try ThemeParser.parse(Data(json.utf8), base: .note62, latest: Theme.builtInSchemaVersion)
        return ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:]))
    }

    private func color(_ hex: String) throws -> RGBA { try #require(RGBA(hex: hex)) }

    // MARK: The five themes look as before

    @Test(arguments: ["note62", "paper", "high-contrast", "studio", "ocean"], Appearance.allCases)
    func theThemesOfSchemaOneKeepThePanel(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        #expect(theme.schemaVersion == 1)
        for accent in [nil, RGBA(hex: "#D9480F")] {
            for options in [[:], ["tintedChrome": OptionValue.bool(true)]] {
                let page = ThemePalette(
                    ActiveTheme(theme: theme, appearance: appearance, accent: accent, options: options))
                #expect(page.tabletInspector == nil)
                // The Mac: the tile of a selected row and the icon on it.
                let panel = page.scoped(to: .inspector)
                #expect(panel.activeInspectorTab.tile == panel.accentSoft)
                #expect(panel.activeInspectorTab.icon == panel.parts.inspectorTabIconActive)
            }
        }
    }

    @Test func anImportedThemeOfSchemaOneColorsTheMacOnly() throws {
        let tokens = ##""inspector": {"bg": "#014E48", "fg": "#FFFFFF"}"##
        #expect(try palette(tokens, schema: 1).tabletInspector == nil)
        #expect(try palette(tokens).tabletInspector != nil)
        #expect(try palette(##""rail": {"bg": "#014E48"}"##).tabletInspector == nil)
    }

    // MARK: A theme that colors the panel

    @Test(arguments: [
        ##""inspector": {"bg": "#EAFCF9", "fg": "#12302D"}"##,
        ##""inspector": {"bg": "#014E48", "bgEnd": "#01302C"}"##,
        ##""inspector": {"bg": "#FFFFFF", "bgEnd": "#C4DCEC", "tabActiveBg": "#014E48", "tabIconActive": "#000000"}"##,
        ##""inspector": {"bgEnd": "#D8E4F0"}"##,
    ])
    func everythingReadsOnThePanel(tokens: String) throws {
        let page = try palette(tokens)
        let panel = try #require(page.tabletInspector)
        #expect(panel == page.scoped(to: .inspector))
        let grounds = panel.grounds
        #expect(grounds == page.resolved.backgrounds(of: .inspector))
        let members = panel.members
        for text in [members.text, members.dangerText, members.warning, members.success] {
            #expect(ThemePalette.worstRatio(text, on: grounds) >= Contrast.aaNormalText)
        }
        // The muted text of a part holds 3 : 1, as in the left panel.
        for icon in [members.muted, members.accent, members.inspectorTabIcon] {
            #expect(ThemePalette.worstRatio(icon, on: grounds) >= Contrast.aaLargeText)
        }
        let active = panel.activeInspectorTab
        let own = page.resolved.sets(.inspectorTabActiveBG)
        let tile = own ? page.resolved[.inspectorTabActiveBG] : members.selectionTile
        #expect(
            ThemePalette.worstRatio(active.iconRGBA, on: grounds.map { tile.composited(over: $0) })
                >= Contrast.aaLargeText)
        #expect(panel.readableStateColors.danger == panel.dangerText)
    }

    @Test func theActiveTabHasItsOwnTile() throws {
        let page = try palette(
            ##""inspector": {"bg": "#EAFCF9", "tabActiveBg": "#014E48", "tabIconActive": "#FFC98F"}"##)
        let active = page.scoped(to: .inspector).activeInspectorTab
        #expect(try active.tile == color("#014E48").color && active.icon == color("#FFC98F").color)
    }

    /// The controls of the system follow the panel, not the appearance of the theme.
    @Test func theControlsOfTheSystemReadOnThePanel() throws {
        let dark = ##""inspector": {"bg": "#014E48", "bgEnd": "#01302C"}"##
        #expect(try palette(dark).tabletInspector?.contentColorScheme == .dark)
        #expect(try palette(##""inspector": {"bg": "#EAFCF9"}"##, .dark).tabletInspector?.contentColorScheme == .light)
    }

    /// A small heading was checked against the gradient of the left panel in every part.
    @Test func aSmallHeadingReadsOnTheGradientOfItsOwnPart() throws {
        let page = try palette(
            ##""inspector": {"bg": "#101010", "bgEnd": "#303030"}, "section": {"fg": "#1A1A1A"}"##)
        let panel = try #require(page.tabletInspector)
        #expect(panel.sectionHeading == panel.muted)
        #expect(try page.sectionHeading == color("#1A1A1A").color)
    }
}

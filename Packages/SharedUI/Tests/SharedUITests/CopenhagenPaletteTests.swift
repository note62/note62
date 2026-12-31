import Testing
import ThemeKit

@testable import SharedUI

extension Theme {
    /// The themes from before schema 2, which no later step may change.
    static let ofSchemaOne = [note62, paper, highContrast, studio, ocean]
}

/// Copenhagen as the window draws it (docs/14, #1653).
@Suite struct CopenhagenPaletteTests {
    private func palettes(_ appearance: Appearance) -> WindowPalettes {
        let frame = ThemePalette(
            ActiveTheme(theme: .copenhagen, appearance: appearance, accent: nil, options: [:]))
        return WindowPalettes(frame: frame, page: frame)
    }

    /// The window replaces a color that does not read; a theme of the app is drawn with the colors it names.
    @Test(arguments: Appearance.allCases) func nothingIsCorrected(appearance: Appearance) {
        let frame = palettes(appearance).frame
        let expected: [(ThemePalette.Area, [(KeyPath<ThemePalette.Members, RGBA>, ColorToken)])] = [
            (.rail, [(\.muted, .railIcon), (\.accentText, .railIconActive), (\.selectionTile, .railActiveBG)]),
            (
                .sidebar,
                [
                    (\.text, .sidebarFG), (\.muted, .sidebarMuted), (\.accent, .accent), (\.treeIcon, .treeIcon),
                    (\.accentText, .treeSelectionFG), (\.selectionTile, .treeSelectionBG),
                    (\.dangerText, .stateDangerText),
                ]
            ),
            (.toolbar, [(\.accent, .accent)]), (.tabBar, [(\.muted, .tabBarFG), (\.accent, .accent)]),
            (.noteBar, [(\.muted, .noteBarFG), (\.accent, .accent)]),
            (
                .inspector,
                [
                    (\.text, .inspectorFG), (\.accent, .accent), (\.inspectorTabIcon, .inspectorTabIcon),
                    (\.inspectorTabIconActive, .inspectorTabIconActive),
                ]
            ),
        ]
        for (area, members) in expected {
            let palette = frame.scoped(to: area)
            for (path, token) in members {
                #expect(palette.members[keyPath: path].hex == frame.resolved[token].hex, "\(area) \(token.rawValue)")
            }
        }
        #expect(frame.members.text == frame.resolved[.text] && frame.members.muted == frame.resolved[.textMuted])
        #expect(frame.prominent?.labelRGBA.hex == "#12302D" && frame.overdue.labelRGBA.hex == "#12302D")
        #expect(frame.scoped(to: .sidebar).selectionStripeRGBA == frame.resolved[.treeSelectionStripe])
    }

    /// The bottom bar of the iPhone and the rail of the iPad: dark green, with the active place on an orange tile.
    @Test(arguments: Appearance.allCases) func theBarsOfThePhoneAndTheTablet(appearance: Appearance) {
        let frame = palettes(appearance).frame
        let bar = frame.bottomBar
        #expect(bar.background == frame.resolved[.railBG].color && bar.tile == frame.resolved[.prominentBG].color)
        #expect(bar.activeRGBA.hex == "#12302D" && bar.palette.members.muted == frame.resolved[.railIcon])
        for columnShown in [false, true] {
            let rail = frame.tabletRail(columnShown: columnShown)
            #expect(rail.fill == .solid(frame.resolved[.railBG].color) && rail.startsBelowClock)
            #expect(rail.tile == frame.resolved[.prominentBG].color && rail.stripe == nil)
            #expect(rail.activeRGBA.hex == "#12302D" && rail.palette.members.muted == frame.resolved[.railIcon])
            #expect(rail.top == frame.scoped(to: .toolbar).chrome)
        }
    }

    /// Today, the entries and the check boxes have the colors of the theme without a correction.
    @Test(arguments: Appearance.allCases) func theCalendarAndTheCheckBoxes(appearance: Appearance) throws {
        let page = palettes(appearance).page.scoped(to: .page)
        #expect(page.calendarToday.labelRGBA == page.resolved[.background])
        #expect(page.checkboxBorder == page.resolved[.checkboxBorder].color)
        for token in [ColorToken.calendarEntryBG, .tableHeadBG] {
            let surface = try #require(page.ownSurface(token))
            #expect(surface.members.text == page.members.text && surface.members.muted == page.members.muted)
        }
    }

    /// A card of the board: the overdue date in the orange pair and the priority in its own color, both as they are.
    @Test(arguments: Appearance.allCases) func theCardsOfTheBoard(appearance: Appearance) throws {
        let page = palettes(appearance).page.scoped(to: .page)
        let card = page.ownSurface(.cardBG) ?? page
        let chip = try #require(card.overdueChip)
        #expect(chip.fillRGBA == card.resolved[.overdueBG] && chip.labelRGBA == card.resolved[.overdueFG])
        #expect(card.cardPriorityRGBA == card.resolved[.syntaxPriority])
    }

    /// The small window of the settings shows the marks of the ribbon; the themes from before keep theirs.
    @Test(arguments: Appearance.allCases) func theThumbnailShowsTheRibbon(appearance: Appearance) {
        let own = ThemePreviewColors(theme: .copenhagen, appearance: appearance)
        #expect(Contrast.ratio(foreground: own.railActive, background: own.rail, over: own.rail) >= 3)
        #expect(Contrast.ratio(foreground: own.railIcon, background: own.rail, over: own.rail) >= 3)
        for theme in Theme.ofSchemaOne {
            let colors = ThemePreviewColors(theme: theme, appearance: appearance)
            #expect(colors.railActive == colors.accent && colors.railIcon == colors.muted.withAlpha(0.6))
        }
    }

    @Test func theRibbonRunsUnderTheButtonsOfTheWindow() {
        let style = Theme.copenhagen.style
        let labeled = RibbonMetrics(showsLabels: true, style: style)
        #expect(labeled.width == 90 && labeled.windowMinWidth == 810 && labeled.runsToTop)
        #expect(labeled.sidebarHeaderLeading == 0 && labeled.tabBarLeading == 8)
        // Too narrow for the buttons: the band stays over it.
        let icons = RibbonMetrics(showsLabels: false, style: style)
        #expect(icons.width == 40 && !icons.runsToTop)
        #expect(style.statusBar.ribbonReachesBottom)
    }
}

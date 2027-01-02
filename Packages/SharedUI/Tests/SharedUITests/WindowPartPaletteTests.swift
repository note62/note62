// swiftlint:disable file_length
// The tests of the rule of the parts share their themes and tables, so they stay in one file.
import Foundation
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

// One suite on purpose: the tests of the rule share the themes and the table of the members of the palette.
// swiftlint:disable:next type_body_length
@Suite struct WindowPartPaletteTests {
    private static let areas: [ThemePalette.Area] = [
        .toolbar, .rail, .sidebar, .tabBar, .activeTab, .noteBar, .inspector, .statusBar,
    ]

    private func palette(
        _ theme: Theme, _ appearance: Appearance, options: [String: OptionValue] = [:]
    ) -> ThemePalette {
        ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: options))
    }

    /// The window of a theme that sets no window token looks as before: every part has the general palette.
    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func aThemeWithoutWindowTokensHasTheSamePaletteInEveryPart(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let setsToken = ColorToken.allCases.contains { $0.isWindowPart && theme.defines($0, in: appearance) }
        guard !setsToken else { return }
        let base = palette(theme, appearance)
        for area in Self.areas {
            #expect(base.scoped(to: area) == base, "\(id) \(appearance) \(area)")
        }
        #expect(base.parts.treeDimFolder == nil)
    }

    /// A purple rail with a pink sidebar: the top bar is one color across both (the sidebar's, unless the theme sets
    /// `toolbar.bg`), never the rail's (issue #920).
    @Test func theToolbarIsTheSidebarsColorOrItsOwnNeverTheRails() throws {
        func theme(_ extra: String) throws -> ThemePalette {
            let json = """
                {"id": "bar", "name": "Bar", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"rail": {"bg": "#7030A0", "icon": "#FFFFFF"},
                                      "sidebar": {"bg": "#F8C8DC", "fg": "#222222"}\(extra)}}}
                """
            return palette(try Theme(json: Data(json.utf8)), .light)
        }
        let inherited = try theme("")
        let bar = inherited.scoped(to: .toolbar)
        #expect(bar.areaBackground == inherited.scoped(to: .sidebar).areaBackground)
        #expect(bar.areaBackground != inherited.scoped(to: .rail).areaBackground)
        #expect(bar.chrome == bar.areaBackground)
        let own = try theme(##", "toolbar": {"bg": "#202020", "fg": "#EEEEEE"}"##)
        #expect(own.scoped(to: .toolbar).areaBackground != own.scoped(to: .sidebar).areaBackground)
        #expect(own.scoped(to: .toolbar).base == RGBA(hex: "#202020"))
        #expect(own.scoped(to: .sidebar).areaBackground == inherited.scoped(to: .sidebar).areaBackground)
    }

    /// The line between the rail and the sidebar is a divider of the window, like the others (issue #920). In the
    /// theme Berlin the rail is colored, so its own hairline is darkened to stay visible on it; the edge of the rail
    /// must not take that one but the `divider` of the window, as the line to the note does.
    @Test(arguments: Appearance.allCases)
    func theEdgeOfTheRailUsesTheDividerOfTheWindow(appearance: Appearance) throws {
        let frame = palette(.studio, appearance)
        #expect(frame.scoped(to: .rail).hairline != frame.hairline, "the premise: the hairline of the rail differs")
        let ribbon = try appSource("RibbonView.swift")
        #expect(ribbon.contains("WindowLine(.vertical, palette: palettes.frame)"))
        #expect(
            !ribbon.contains("chrome.hairline.frame(width: 1)"), "the edge is not drawn with the hairline of the rail")
        // The other dividers: the line to the note (`PanelDivider`) and the one under the top bar are the frame's too.
        #expect(try appSource("PanelDivider.swift").contains("WindowLine(.vertical, palette: chrome)"))
        #expect(frame.scoped(to: .rail).divider == frame.divider, "every part has the divider of the window (#944)")
        #expect(frame.scoped(to: .toolbar).hairline == frame.hairline)
    }

    @Test func theTintedChromeFollowsTheBarsTheThemeDoesNotColorItself() {
        let tinted = palette(.note62, .light, options: ["tintedChrome": .bool(true), "chromeAmount": .number(0.2)])
        let plain = palette(.note62, .light)
        #expect(tinted.chrome != plain.chrome)
        for area in [ThemePalette.Area.rail, .sidebar, .tabBar, .statusBar] {
            #expect(tinted.scoped(to: area).chrome == tinted.chrome, "\(area)")
        }
        #expect(tinted.scoped(to: .sidebar) != plain.scoped(to: .sidebar))
    }

    @Test func aThemeThatSetsWindowTokensChangesOnlyThoseParts() throws {
        let theme = try Theme(
            json: Data(
                ##"""
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"statusBar": {"bg": "#1F3A63", "fg": "#DCE6F5"},
                                      "tree": {"selection": {"bg": "#D1D7E3"}, "dimFolder": "#ACACAC"}}}}
                """##.utf8))
        let base = palette(theme, .light)
        #expect(base.scoped(to: .statusBar).chrome != base.chrome)
        #expect(base.scoped(to: .statusBar).muted != base.muted)
        #expect(base.scoped(to: .sidebar).accentSoft != base.accentSoft)
        #expect(base.scoped(to: .sidebar).chrome == base.chrome)
        #expect(base.scoped(to: .tabBar) == base)
        #expect(base.parts.treeDimFolder != nil)
    }

    @Test func theInspectorTakesTheWholeSelectionPairForItsChips() throws {
        let theme = try Theme(
            json: Data(
                ##"""
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"tree": {"selection": {"bg": "#D1D7E3", "fg": "#2A55A0"}}}}}
                """##.utf8))
        let base = palette(theme, .light)
        let inspector = base.scoped(to: .inspector)
        #expect(inspector.accentSoft == base.scoped(to: .sidebar).accentSoft)
        #expect(inspector.accentText == base.scoped(to: .sidebar).accentText)
        #expect(inspector.accentText != base.accentText)
    }

    @Test func aBarTheThemeColorsItselfGivesItsChipsItsOwnText() throws {
        let theme = try Theme(
            json: Data(
                ##"""
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["dark"],
                 "tokens": {"dark": {"statusBar": {"bg": "#1F3A63", "fg": "#DCE6F5"}}}}
                """##.utf8))
        let base = palette(theme, .dark)
        let bar = base.scoped(to: .statusBar)
        #expect(bar.accentText == bar.muted)
        #expect(bar.accentSoft != base.accentSoft)
        #expect(bar.hover != base.hover)
        #expect(palette(.note62, .dark).scoped(to: .statusBar).hover == palette(.note62, .dark).hover)
        #expect(palette(.note62, .dark).scoped(to: .statusBar).danger == palette(.note62, .dark).danger)
        // A theme that leaves the bar alone keeps the pair.
        #expect(palette(.note62, .dark).scoped(to: .statusBar).accentText == palette(.note62, .dark).accentText)
    }

    @Test func aBarTheThemeColorsItselfKeepsTheHoverOfItsButtonsReadable() throws {
        let theme = try Theme(
            json: Data(
                ##"""
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"statusBar": {"bg": "#000000", "fg": "#FFFFFF"}}}}
                """##.utf8))
        let base = palette(theme, .light)
        #expect(base.scoped(to: .statusBar).text == base.scoped(to: .statusBar).muted)
        #expect(base.scoped(to: .statusBar).text != base.text)
        #expect(palette(.note62, .light).scoped(to: .statusBar).text == palette(.note62, .light).text)
    }

    @Test func aTabTheThemeColorsItselfGivesItsCloseButtonTheTextOfTheTab() throws {
        let theme = try Theme(
            json: Data(
                ##"""
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"tab": {"active": {"bg": "#202020", "fg": "#F0F0F0"}}}}}
                """##.utf8))
        let base = palette(theme, .light)
        let tab = base.scoped(to: .activeTab)
        #expect(tab.muted != base.muted)
        #expect(tab.muted != tab.background)
        #expect(palette(.note62, .light).scoped(to: .activeTab).muted == palette(.note62, .light).muted)
    }

    // MARK: - The rule of the parts the theme colors itself (docs/14)

    private static let coloredAreas: [(area: ThemePalette.Area, tokens: String)] = [
        (.toolbar, ##""toolbar": {"bg": "BG", "fg": "FG"}"##),
        (.rail, ##""rail": {"bg": "BG", "icon": "FG"}"##),
        (.sidebar, ##""sidebar": {"bg": "BG", "fg": "FG"}"##),
        (.tabBar, ##""tabBar": {"bg": "BG", "fg": "FG"}"##),
        (.activeTab, ##""tab": {"active": {"bg": "BG", "fg": "FG"}}"##),
        (.noteBar, ##""noteBar": {"bg": "BG", "fg": "FG"}"##),
        (.inspector, ##""inspector": {"bg": "BG", "fg": "FG"}"##),
        (.statusBar, ##""statusBar": {"bg": "BG", "fg": "FG"}"##),
    ]

    private func coloredTheme(
        _ tokens: String, background: String, foreground: String, _ appearance: Appearance
    ) throws -> Theme {
        let body = tokens.replacingOccurrences(of: "BG", with: background).replacingOccurrences(
            of: "FG", with: foreground)
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["\(appearance.rawValue)"],
             "tokens": {"\(appearance.rawValue)": {\(body)}}}
            """
        return try Theme(json: Data(json.utf8))
    }

    /// Black bar with white text in a light theme, white bar with black text in a dark one: whatever the theme
    /// leaves to the page (dark text, light text), every foreground of the part holds its contrast on the bar.
    @Test(arguments: [
        (Appearance.light, "#000000", "#FFFFFF"), (Appearance.dark, "#FFFFFF", "#000000"),
        // The color of the default `syntax.marker`: what the faint marks would be, 1 : 1 on it.
        (Appearance.light, "#9AA1AD", "#000000"), (Appearance.dark, "#9AA1AD", "#000000"),
    ])
    func everyForegroundOfAColoredPartIsReadableOnIt(
        appearance: Appearance, background: String, foreground: String
    ) throws {
        for (area, tokens) in Self.coloredAreas {
            let theme = try coloredTheme(tokens, background: background, foreground: foreground, appearance)
            let base = palette(theme, appearance)
            let found = try #require(base.foregrounds(for: area), "\(area)")
            let bar = found.background
            let name = "\(appearance) \(area)"
            expectReadable(found, name)
            // The colors of the tokens the views read directly, the unset ones too.
            for (key, color) in base.adjustedParts(for: area, found) {
                let tileBase = key == .inspectorTabIconActive ? found.selection.composited(over: bar) : bar
                let minimum: Double = key.group == .text ? 4.5 : 3
                #expect(Self.drawnRatio(color, tileBase) >= minimum, "\(key) \(name)")
            }
            // The palette of the part has these colors.
            let scoped = base.scoped(to: area)
            #expect(scoped.text == found.text.color, "palette text \(name)")
            #expect(scoped.muted == found.muted.color, "palette muted \(name)")
            #expect(scoped.hover == found.hover.color, "palette hover \(name)")
            #expect(scoped.faint == found.faint.color, "palette faint \(name)")
            #expect(scoped.border == found.border.color, "palette border \(name)")
            #expect(scoped.hairline == found.hairline.color, "palette hairline \(name)")
            #expect(scoped.danger == found.danger.color && scoped.dangerText == found.dangerText.color)
            #expect(scoped.accent == found.accent.color)
            // The text of the selected row is the pair chosen with the painted tile (see `resolvingTiles`).
            #expect(scoped.accentText == scoped.members.accentText.color)
        }
    }

    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func aPartTheThemeLeavesAloneHasNoForegroundsToFix(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let base = palette(theme, appearance)
        for area in Self.areas where theme.defines(.sidebarBG, in: appearance) == false {
            let own = ColorToken.allCases.filter { $0.isWindowPart && theme.defines($0, in: appearance) }
            if own.isEmpty { #expect(base.foregrounds(for: area) == nil, "\(id) \(appearance) \(area)") }
        }
    }

    /// A lit note icon of the ribbon (#1208) is the accent text of the ribbon without its tile, on the ribbon itself
    /// and on the tile under the pointer. The themes of schema 2, whose tile is light on a dark
    /// ribbon, have a color of its own for it (`ribbonLit`).
    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func aLitIconOfTheRibbonIsReadableWithoutItsTile(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let base = palette(theme, appearance)
        let tokens = try #require(theme.resolved(appearance) ?? theme.resolved(.light))
        let found = base.foregrounds(for: .rail)
        let lit = theme.schemaVersion == 2 ? base.scoped(to: .rail).ribbonLitRGBA : found?.accentText
        let icon = lit ?? tokens[.railIconActive]
        let ribbon = found?.background ?? tokens[.railBG].composited(over: tokens[.background].withAlpha(1))
        let pointer = (found?.hover ?? tokens[.hoverBG]).composited(over: ribbon)
        #expect(Self.drawnRatio(icon, ribbon) >= 3, "\(id) \(appearance)")
        #expect(Self.drawnRatio(icon, pointer) >= 3, "under the pointer, \(id) \(appearance)")
    }

    /// A surface with its own background gets the general palette back, in every part of the window.
    @Test func aSurfaceWithItsOwnBackgroundGetsThePagePalette() throws {
        for (area, tokens) in Self.coloredAreas {
            let theme = try coloredTheme(tokens, background: "#000000", foreground: "#FFFFFF", .light)
            let base = palette(theme, .light)
            #expect(base.scoped(to: area).scoped(to: .page) == base.scoped(to: .page), "\(area)")
            let page = base.scoped(to: area).scoped(to: .page)
            #expect(page.text == base.text && page.muted == base.muted && page.background == base.background)
            #expect(page.dangerText == base.dangerText && page.hover == base.hover && page.chrome == base.chrome)
        }
    }

    /// The contrast of a color as it is drawn: a translucent one over the background it lies on.
    static func drawnRatio(_ color: RGBA, _ base: RGBA) -> Double {
        Contrast.ratio(color.composited(over: base), base)
    }

    private struct Check {
        var color: RGBA
        var base: RGBA
        var minimum: Double
    }

    /// Every member of the palette the window draws on a background, with the contrast it must hold there.
    private func expectReadable(_ found: ThemePalette.Foregrounds, _ name: String) {
        let bar = found.background
        let underPointer = found.hover.composited(over: bar)
        let tile = found.selection.composited(over: bar)
        // Every member of the palette the window draws in a part, with the contrast it must hold. The list is
        // checked against the members of the palette below: a new member has to be put here (or declared exempt).
        let checks: [String: Check] = [
            "text": Check(color: found.text, base: bar, minimum: 4.5),
            "muted": Check(color: found.muted, base: bar, minimum: 3),
            "faint": Check(color: found.faint, base: bar, minimum: 3),
            "accent": Check(color: found.accent, base: bar, minimum: 3),
            "danger": Check(color: found.danger, base: bar, minimum: 3),
            "dangerText": Check(color: found.dangerText, base: bar, minimum: 4.5),
            "success": Check(color: found.success, base: bar, minimum: 4.5),
            "warning": Check(color: found.warning, base: bar, minimum: 4.5),
            "accentText": Check(color: found.accentText, base: tile, minimum: 3),
            "accentFill": Check(color: found.accentFill, base: bar, minimum: 3),
            "onAccentFill": Check(
                color: found.onAccentFill, base: found.accentFill.composited(over: bar), minimum: 4.5),
            "border": Check(color: found.border, base: bar, minimum: ThemePalette.lineContrast),
            "hairline": Check(color: found.hairline, base: bar, minimum: ThemePalette.lineContrast),
            "hover": Check(color: found.text, base: underPointer, minimum: 4.5),
            "accentSoft": Check(color: found.accentText, base: tile, minimum: 3),
        ]
        for (member, check) in checks {
            #expect(Self.drawnRatio(check.color, check.base) >= check.minimum, "\(member) \(name)")
        }
        #expect(Set(checks.keys).isSubset(of: Self.checkedMembers), "unknown member")
    }

    /// The members of the palette the rule above checks (a contrast each), and the ones it does not and why.
    static let checkedMembers: Set<String> = [
        "text", "muted", "faint", "accent", "accentFill", "onAccentFill", "accentText", "accentSoft", "danger",
        "dangerText", "success", "warning", "border", "hairline",
        "hover",
    ]
    static let exemptMembers: Set<String> = [
        // The backgrounds of the parts themselves.
        "background", "chrome",
        // Not a color of the window around the editor, or not drawn in any part: the font, the task rows (only on
        // the page), the diff colors (pairs that carry their own background, on the cards of the page).
        "uiFont", "style", "priority", "tag", "addedBackground", "addedText", "removedBackground", "removedText",
        // The tokens the views read directly: `adjustedParts`, checked below.
        "parts",
        // The inner state of the palette.
        "areas", "resolved", "defined", "isDark", "origin", "baseColor", "statusRGBA", "members", "paintsGradient",
        "paintedGrounds", "schemaVersion",
        // Set only for the lists of the phone, which are on the page (PhoneListSelectionTests).
        "selectedRowMuted",
        // The divider (`ThinDivider`, #944): the theme's token as it is, the same in every part, not adjusted.
        "divider",
    ]

    /// Fails when somebody adds a member to `ThemePalette` and puts it in neither list: it would be drawn in the
    /// parts of the window without the rule.
    @Test func everyMemberOfThePaletteIsCheckedOrDeclaredExempt() {
        let members = Set(Mirror(reflecting: ThemePalette.fallback).children.compactMap(\.label))
        let known = Self.checkedMembers.union(Self.exemptMembers)
        #expect(members.subtracting(known).isEmpty, "not covered by the rule: \(members.subtracting(known).sorted())")
        #expect(known.subtracting(members).isEmpty, "no longer a member: \(known.subtracting(members).sorted())")
    }

    /// The page palette is the original palette of the theme, whatever part it is asked for in: no member of it
    /// is left over from the part (a `faint` or `border` made for a dark panel).
    @Test(arguments: [Appearance.light, Appearance.dark])
    func thePagePaletteInsideAColoredPartIsThePagePaletteOutsideIt(appearance: Appearance) throws {
        let (background, foreground) = appearance == .light ? ("#5B6270", "#FFFFFF") : ("#E0E0E0", "#000000")
        let outsideMembers = { (palette: ThemePalette) in
            Dictionary(
                uniqueKeysWithValues: Mirror(reflecting: palette).children.compactMap { child in
                    child.label.map { ($0, "\(child.value)") }
                })
        }
        for (area, tokens) in Self.coloredAreas {
            let theme = try coloredTheme(tokens, background: background, foreground: foreground, appearance)
            let base = palette(theme, appearance)
            let inside = outsideMembers(base.scoped(to: area).scoped(to: .page))
            let outside = outsideMembers(base.scoped(to: .page))
            #expect(Set(inside.keys) == Set(outside.keys))
            for (member, value) in outside where member != "origin" {
                #expect(inside[member] == value, "\(member) in \(area)")
            }
            // And a part is not the page: something did change in it.
            #expect(outsideMembers(base.scoped(to: area)) != outside, "\(area)")
        }
    }

    /// `scoped(to: .page)` of any nested palette is the original page palette: of a part, of a surface, of a surface
    /// in a part and of a surface in a surface.
    @Test func thePagePaletteOfAnyNestedPaletteIsTheOriginalOne() throws {
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"agent": {"composerBg": "#000000"}, "diff": {"removedBg": "#00000080"},
                                  "sidebar": {"bg": "#5B6270", "fg": "#FFFFFF"}}}}
            """
        let base = palette(try Theme(json: Data(json.utf8)), .light)
        let members = { (palette: ThemePalette) in
            Dictionary(
                uniqueKeysWithValues: Mirror(reflecting: palette).children.compactMap { child in
                    child.label.map { ($0, "\(child.value)") }
                })
        }
        let original = base.scoped(to: .page)
        let nested: [String: ThemePalette] = [
            "part": base.scoped(to: .sidebar),
            "surface": base.onSurface(.agentComposerBG),
            "surface in a part": base.scoped(to: .sidebar).onSurface(.agentComposerBG),
            "surface in a surface": base.onSurface(.agentComposerBG).onSurface(.diffRemovedBG),
            "part in a surface": base.onSurface(.agentComposerBG).scoped(to: .sidebar),
        ]
        for (name, palette) in nested {
            let page = palette.scoped(to: .page)
            #expect(page == original, Comment(rawValue: name))
            for (member, value) in members(original) where member != "origin" {
                #expect(members(page)[member] == value, "\(member) in \(name)")
            }
        }
    }

    /// The system controls of a part take its colors only when the theme colors the part.
    @Test func aPartIsColoredOnlyWhenTheThemeColorsIt() throws {
        for area in Self.areas {
            #expect(!palette(.note62, .light).isColored(area), "\(area)")
            #expect(!palette(.paper, .dark).isColored(area), "\(area)")
        }
        for (area, tokens) in Self.coloredAreas {
            let theme = try coloredTheme(tokens, background: "#000000", foreground: "#FFFFFF", .light)
            let base = palette(theme, .light)
            #expect(base.isColored(area), "\(area)")
            // The other parts stay as they were.
            // The sidebar colors the top bar with it (the bar falls back to the sidebar).
            let expected: Set<ThemePalette.Area> = area == .sidebar ? [.sidebar, .toolbar] : [area]
            let colored: Set<ThemePalette.Area> = Set(Self.areas.filter { base.isColored($0) })
            #expect(colored == expected, "only \(area)")
        }
    }

    /// A translucent foreground is measured as drawn: white at 12 % on black is not 21 : 1.
    @Test func aTranslucentForegroundIsMeasuredOverItsBackground() throws {
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"sidebar": {"bg": "#000000", "fg": "#FFFFFF", "muted": "#FFFFFF20"},
                                  "tree": {"file": "#FFFFFF20", "icon": "#FFFFFF20"}}}}
            """
        let base = palette(try Theme(json: Data(json.utf8)), .light)
        let found = try #require(base.foregrounds(for: .sidebar))
        // The translucent colors do not pass as they are: the muted text and the parts are replaced.
        expectReadable(found, "translucent")
        #expect(Self.drawnRatio(found.muted, found.background) >= 3)
        for (key, color) in base.adjustedParts(for: .sidebar, found) {
            let minimum: Double = key.group == .text ? 4.5 : 3
            #expect(Self.drawnRatio(color, found.background) >= minimum, "\(key)")
        }
        let scoped = base.scoped(to: .sidebar)
        #expect(scoped.parts.treeFile != base.parts.treeFile)
        #expect(scoped.parts.treeIcon != base.parts.treeIcon)
    }

    /// The fill of the primary button stays visible and its label readable on a surface of the accent's own color.
    @Test func thePrimaryButtonFillSurvivesASurfaceOfTheAccentColor() throws {
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"accent": "#1F6FEB", "agent": {"composerBg": "#1F6FEB"}}}}
            """
        let base = palette(try Theme(json: Data(json.utf8)), .light)
        let found = try #require(base.scoped(to: .page).surfaceForegrounds(.agentComposerBG))
        #expect(Self.drawnRatio(found.accentFill, found.background) >= 3)
        #expect(Self.drawnRatio(found.onAccentFill, found.accentFill.composited(over: found.background)) >= 4.5)
        // Everywhere else the fill is the accent with a white label, as before.
        let plain = palette(.note62, .light)
        #expect(plain.accentFill == plain.accent && plain.onAccentFill == .white)
        #expect(base.onSurface(.agentComposerBG).accentFill != base.accentFill)
    }

    // MARK: - Tinted surfaces

    /// The places a tinted surface lies in: the page, and every part of a hostile theme (a mid-gray bar with white
    /// text, the example of the review) that colors it.
    private func tintBases(_ theme: Theme, _ appearance: Appearance) throws -> [(String, ThemePalette)] {
        var bases = [("page", palette(theme, appearance).scoped(to: .page))]
        if theme.id == "parts" {
            for (area, tokens) in Self.coloredAreas {
                let hostile = try coloredTheme(tokens, background: "#5B6270", foreground: "#FFFFFF", appearance)
                bases.append(("\(area)", palette(hostile, appearance).scoped(to: area)))
            }
        }
        return bases
    }

    /// Every kind of tinted surface (removed, added, danger, accent, warning, success, border), in every built-in
    /// theme and in the hostile one, in the page and in every colored part: the text and the secondary text read on
    /// the color the surface really has (the tint composed over what it lies on).
    @Test(arguments: Appearance.allCases)
    func everyTintedSurfaceHasReadableTextOnItsComposedColor(appearance: Appearance) throws {
        let hostile = try coloredTheme(
            Self.coloredAreas[0].tokens, background: "#5B6270", foreground: "#FFFFFF", appearance)
        for theme in Theme.builtIn + [hostile] where theme.supports(appearance) {
            for (place, base) in try tintBases(theme, appearance) {
                for tint in ThemePalette.Tint.allCases {
                    let found = base.tintForegrounds(tint)
                    let name = "\(theme.id) \(appearance) \(place) \(tint)"
                    expectReadable(found, name)
                    #expect(Self.drawnRatio(found.text, found.background) >= 4.5, "text \(name)")
                    #expect(Self.drawnRatio(found.muted, found.background) >= 4.5, "secondary text \(name)")
                    #expect(Self.drawnRatio(found.dangerText, found.background) >= 4.5, "danger text \(name)")
                }
            }
        }
    }

    /// A theme that sets only the background of a part, only its foreground, or a tint that equals what it lies on:
    /// the foregrounds of every part and of every kind of tint still hold their contrast on the color really painted.
    @Test(arguments: [(Appearance.light, "#000000", "#FFFFFF"), (Appearance.dark, "#FFFFFF", "#000000")])
    func aPartWithOnlyItsBackgroundOrOnlyItsForegroundSetStillReads(
        appearance: Appearance, background: String, foreground: String
    ) throws {
        for (area, tokens) in Self.coloredAreas {
            let backgroundOnly = tokens.replacingOccurrences(of: ", \"fg\": \"FG\"", with: "")
                .replacingOccurrences(of: ", \"icon\": \"FG\"", with: "")
            let foregroundOnly = tokens.replacingOccurrences(of: "\"bg\": \"BG\", ", with: "")
            for (kind, source) in [("only bg", backgroundOnly), ("only fg", foregroundOnly)] {
                let theme = try coloredTheme(source, background: background, foreground: foreground, appearance)
                let base = palette(theme, appearance)
                let found = try #require(base.foregrounds(for: area), "\(kind) \(area)")
                expectReadable(found, "\(kind) \(appearance) \(area)")
                #expect(base.scoped(to: area).text == found.text.color, "\(kind) \(area)")
            }
        }
    }

    /// A tint equal to the background it lies on (black "removed" over a black panel): the palette still paints
    /// the composed color, and the foregrounds read on it.
    @Test(arguments: Appearance.allCases)
    func aTintEqualToItsBackgroundGivesThePaletteOfThatColor(appearance: Appearance) throws {
        let dark = appearance == .dark
        let ink = dark ? "#FFFFFF" : "#000000"
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["\(appearance.rawValue)"],
             "tokens": {"\(appearance.rawValue)": {
               "inspector": {"bg": "\(ink)", "fg": "\(dark ? "#000000" : "#FFFFFF")"},
               "diff": {"removedBg": "\(ink)", "addedBg": "\(ink)"},
               "border": "\(ink)"}}}
            """
        let base = palette(try Theme(json: Data(json.utf8)), appearance)
        let inspector = base.scoped(to: .inspector)
        for tint in ThemePalette.Tint.allCases {
            let found = inspector.tintForegrounds(tint)
            expectReadable(found, "\(appearance) \(tint)")
            #expect(Self.drawnRatio(found.muted, found.background) >= 4.5, "secondary \(tint)")
            // The palette paints exactly the color the foregrounds were worked out for.
            #expect(inspector.onTint(tint).background == found.background.color, "\(tint)")
        }
    }

    // MARK: - What a part is drawn over

    /// The parent of every part (nil is the window), as the views draw them: the active tab lies in the bar of the
    /// tabs, everything else directly on the window.
    private static let parents: [ThemePalette.Area: ThemePalette.Area?] = [
        .toolbar: nil, .rail: nil, .sidebar: nil, .tabBar: nil, .activeTab: .tabBar, .noteBar: nil, .inspector: nil,
        .statusBar: nil, .page: nil,
    ]

    private func appSource(_ file: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("Apps/Note62-macOS/" + file), encoding: .utf8)
    }

    /// The table of the parents covers every part and agrees with how the views draw: the parts that lie directly on
    /// the window get their area from the window, the active tab is drawn inside the bar of the tabs and takes the
    /// palette of the page over the frame.
    @Test func thePartsDeclareTheParentTheViewsDrawThemOver() throws {
        #expect(Set(ThemePalette.Area.allCases) == Set(Self.parents.keys))
        for area in ThemePalette.Area.allCases { #expect(area.parent == Self.parents[area] ?? nil, "\(area)") }
        let window = try appSource("MainWindowView.swift")
        for area in ["rail", "sidebar", "inspector"] {
            #expect(window.contains(".chromeArea(.\(area))"), "\(area) is a part of the window")
        }
        // The band of the status bar is not in every look of the bar.
        #expect(window.contains(".modifier(StatusBarBand())"))
        #expect(try appSource("StatusBarBand.swift").contains(".chromeArea(.statusBar)"))
        #expect(try appSource("NoteDetailView.swift").contains(".chromeArea(.tabBar)"))
        // The top bar is one band over the rail and the header of the sidebar: both draw it.
        #expect(try appSource("RibbonView.swift").contains(".chromeArea(.toolbar)"))
        #expect(try appSource("SidebarView.swift").contains(".chromeArea(.toolbar)"))
        // The active tab is a tab of the bar: drawn in `TabBarView`, with the palette of the page over the frame.
        let tabs = try appSource("TabBarView.swift")
        #expect(tabs.contains("palettes.palette(for: .activeTab(") && tabs.contains("fill(chrome.areaBackground)"))
        #expect(try appSource("../../Packages/SharedUI/Sources/SharedUI/WindowPalettes.swift").contains("over: frame"))
    }

    /// Every part with a transparent background over a contrasting parent: the colors are worked out for what is
    /// really drawn, black (for the active tab: the black bar of the tabs over a white window).
    @Test func aTransparentPartIsComposedOverItsRealParent() throws {
        for (area, tokens) in Self.coloredAreas {
            let tabs = area == .activeTab
            let window = tabs ? "#FFFFFF" : "#000000"
            let bar = tabs ? ", \"tabBar\": {\"bg\": \"#000000\"}" : ""
            let body = tokens.replacingOccurrences(of: "\"BG\"", with: "\"#00000000\"")
                .replacingOccurrences(of: "\"FG\"", with: "\"#FFFFFF\"")
            let json = """
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"background": "\(window)", \(body)\(bar)}}}
                """
            let base = palette(try Theme(json: Data(json.utf8)), .light)
            let found = try #require(base.foregrounds(for: area), "\(area)")
            #expect(found.background == RGBA(red: 0, green: 0, blue: 0), "\(area) is drawn over black")
            expectReadable(found, "transparent \(area)")
            #expect(base.scoped(to: area).base == found.background, "\(area)")
            // The part paints exactly that color, opaque, and so does every member a view may paint with.
            let painted = base.scoped(to: area)
            #expect(painted.areaBackground == found.background.color, "painted \(area)")
            switch area {
            case .toolbar, .rail, .sidebar, .tabBar, .statusBar:
                #expect(painted.chrome == painted.areaBackground, "\(area)")
            case .activeTab, .noteBar: #expect(painted.background == painted.areaBackground, "\(area)")
            case .inspector, .page: break
            }
        }
    }

    /// The background of a part is painted by one modifier (`chromeArea`) with the composed color the foregrounds
    /// were worked out for: no view of a part paints its own, translucent or not.
    @Test func nobodyPaintsTheBackgroundOfAPartButTheModifier() throws {
        for file in ["RibbonView", "SidebarView", "TabBarView", "StatusBarView", "InspectorPanel"] {
            let text = try appSource(file + ".swift")
            #expect(!text.contains(".background(chrome.chrome"), "\(file) paints the chrome of its part")
            #expect(!text.contains("inspectorBackground"), "\(file) paints the panel on the right")
        }
        let modifier = try appSource("ChromePalette.swift")
        #expect(modifier.contains("scoped.fill(of: area, inside: chrome)") && modifier.contains(".background(fill)"))
        // The tab and the bar of the note are parts of the palettes of the window: they paint `areaBackground`.
        #expect(try appSource("TabBarView.swift").contains("fill(chrome.areaBackground)"))
        #expect(try appSource("NoteBarView.swift").contains(".background(chrome.areaBackground)"))
        // The other places that paint `chrome.chrome` are windows, sheets, popovers and the page, not parts.
        let allowed: Set<String> = [
            "ConflictsWindow", "EmptyWindowView", "DuePopover", "HomePageSettings", "NewItemSheet", "PalettePanel",
            "NewVaultSheet", "SettingsView", "TaskViewPanel", "UndoToast", "ViewTableView", "ViewQueryEditorView",
            "ViewNameSheets", "ViewKanbanView", "ViewCalendarView", "CaptureDeskView", "JournalViews",
        ]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Apps/Note62-macOS")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
        for file in files where !allowed.contains(String(file.dropLast(6))) {
            let text = try appSource(file)
            #expect(!text.contains(".background(chrome.chrome"), "\(file) paints the chrome by hand")
        }
    }

    /// The window under the icon in the menu bar looks like the sidebar (#1331): it paints the fill of that part, not
    /// the page, and its boxes the one color made for them.
    @Test func theMenuBarWindowPaintsTheSidebarAndItsBoxes() throws {
        let window = try appSource("MenuWindowView.swift")
        #expect(window.contains(".background(palettes.fill.style)") && window.contains("palettes.window"))
        for file in ["MenuWindowView", "MenuWindowTasks", "MenuWindowSearch"] {
            let text = try appSource(file + ".swift")
            #expect(!text.contains("chrome.background") && !text.contains("chrome.chrome"), "\(file)")
            #expect(text.contains("box.areaBackground"), "\(file) has a box")
        }
    }

    /// The same with a note surface of its own look: the frame has the black bar of the tabs, the page of the note
    /// is white and its active tab transparent: the tab is composed over the bar of the frame.
    @Test func theActiveTabOfAPageWithAnotherLookIsComposedOverTheBarOfTheFrame() throws {
        let frame = try Theme(
            json: Data(
                """
                {"id": "frame", "name": "Frame", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"background": "#FFFFFF", "tabBar": {"bg": "#000000", "fg": "#FFFFFF"}}}}
                """.utf8))
        let surface = try Theme(
            json: Data(
                """
                {"id": "page", "name": "Page", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"background": "#FFFFFF", "tab": {"active": {"bg": "#00000000", "fg": "#FFFFFF"}}}}}
                """.utf8))
        func active(_ theme: Theme) -> ActiveTheme {
            ActiveTheme(theme: theme, appearance: .light, accent: nil, options: [:])
        }
        let palettes = WindowPalettes(app: active(frame), surface: active(surface))
        let tab = palettes.palette(for: .activeTab(.note))
        #expect(tab.base == RGBA(red: 0, green: 0, blue: 0))
        // Over the page alone it would be light: the white title would be replaced by black on the black bar.
        let alone = palette(surface, .light).scoped(to: .activeTab)
        #expect(alone.base != RGBA(red: 0, green: 0, blue: 0))
    }

    /// The report of ThemeKit and the palette of the app read one hierarchy of backgrounds: for every pair of the
    /// report that lies in a part of the window, its background is the composed background the palette paints, in
    /// every built-in theme and in themes with transparent backgrounds over a contrasting parent.
    @Test(arguments: Appearance.allCases)
    func theBackgroundOfEveryPairOfTheReportIsTheOneThePalettePaints(appearance: Appearance) throws {
        let name = appearance.rawValue
        let hostile = try Theme(
            json: Data(
                """
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["\(name)"],
                 "tokens": {"\(name)": {"background": "#FFFFFF",
                   "tabBar": {"bg": "#000000"}, "tab": {"active": {"bg": "#00000000", "fg": "#FFFFFF"}},
                   "sidebar": {"bg": "#00000080"}, "inspector": {"bg": "#00000040"},
                   "tree": {"selection": {"bg": "#FFFFFF30"}}}}}
                """.utf8))
        for theme in Theme.builtIn + [hostile] where theme.supports(appearance) {
            let tokens = try #require(theme.resolved(appearance))
            let base = palette(theme, appearance)
            for pair in ContrastPair.windowParts {
                guard let windowArea = pair.area else { continue }
                let painted = base.scoped(to: ThemePalette.Area(windowArea)).base
                let expected =
                    pair.background == windowArea.backgroundToken
                    ? painted : tokens[pair.background].composited(over: painted)
                // Along a gradient the report measures several colors; the one the palette starts with is among them.
                #expect(
                    tokens.effectiveBackgrounds(of: pair).contains(expected),
                    "\(theme.id) \(appearance) \(pair.foreground)")
            }
        }
    }

    /// One function chooses every state background with its foreground: no option holds, no tile is used.
    @Test func aStateBackgroundNoForegroundHoldsOnIsDropped() {
        let black = RGBA(red: 0, green: 0, blue: 0)
        let white = RGBA(red: 1, green: 1, blue: 1)
        let chosen = ThemePalette.resolveState(
            options: [(tile: white, foreground: white)], minimum: 4.5, on: black, fallback: white)
        #expect(chosen.tile.alpha == 0)
        #expect(chosen.foreground == white)
        let kept = ThemePalette.resolveState(
            options: [(tile: white, foreground: white), (tile: white.withAlpha(0.1), foreground: white)], minimum: 4.5,
            on: black, fallback: white)
        #expect(kept.tile.alpha == 0.1)
    }

    // MARK: - Every color of the palette has a category

    /// Every color member of the palette (the ones of `ThemePalette` and of its `parts`) belongs to exactly one
    /// category: (a) a foreground drawn straight on a row, corrected against the tile of a state (`Members`),
    /// (b) a foreground on a background of its own, a pair, (c) a background or an edge, (d) exempt, with the reason.
    private static let directForegrounds: Set<String> = [
        "text", "muted", "faint", "accent", "danger", "dangerText", "success", "warning", "tag", "priority",
        "accentText", "treeFolder", "treeFile", "treeIcon", "noteBarText", "inspectorTabIcon",
        "inspectorTabIconActive", "statusBarIcon",
    ]
    /// The pairs: the foreground and the background it is drawn on (the chip of a date, the fill of a button, the
    /// lines of a diff, the bubble of the user).
    private static let pairs: [String: String] = [
        "accentText": "accentSoft", "onAccentFill": "accentFill", "addedText": "addedBackground",
        "removedText": "removedBackground", "agentUserText": "agentUserBackground",
    ]
    private static let backgroundsAndEdges: Set<String> = [
        "background", "chrome", "border", "hairline", "hover", "accentSoft", "accentFill", "addedBackground",
        "removedBackground", "railBackground", "sidebarBackground", "tabActiveIndicator", "inspectorBackground",
        "agentUserBackground", "agentComposerBackground", "agentComposerBorder", "divider",
    ]
    private static let exemptColors: [String: String] = [
        "treeDimFolder": "dimmed on purpose and only when the theme sets it",
        "selectedRowMuted": "on the tile of a selected row of the phone only (PhoneListSelectionTests)",
    ]

    /// Fails when a color is added to the palette (or to its `parts`) and put in no category, and when the table of
    /// the foregrounds of a state is not exactly the direct ones.
    @Test func everyColorOfThePaletteHasACategory() {
        let palette = ThemePalette.fallback
        let top = Mirror(reflecting: palette).children.filter {
            $0.value is Color || $0.value is Color?
        }.compactMap(\.label)
        let parts = Mirror(reflecting: palette.parts).children.compactMap(\.label)
        let known = Self.directForegrounds.union(Self.pairs.keys).union(Self.backgroundsAndEdges)
            .union(Self.exemptColors.keys)
        for name in top + parts { #expect(known.contains(name), "\(name) is in no category") }
        // The direct foregrounds are exactly the members of the palette of a state.
        let members = Set(Mirror(reflecting: palette.members).children.compactMap(\.label))
            .subtracting(["hoverTile", "selectionTile"])
        #expect(
            members == Self.directForegrounds, "state table: \(members.symmetricDifference(Self.directForegrounds))")
        // A pair names a background of the palette.
        for (_, background) in Self.pairs { #expect(Self.backgroundsAndEdges.contains(background), "\(background)") }
    }

    // MARK: - The tiles of the states

    /// What a row draws on the tile of a state does not change with the state: every foreground of the set of the part
    /// holds on the tile really painted (the one of the theme, a derived one, or none), and, under the pointer, on the
    /// part itself. The selected row has its pair (tile and text), and an explicit text of the theme survives.
    private func expectTilesHold(_ palette: ThemePalette, area: ThemePalette.Area?, _ name: String) {
        let bar = palette.base
        let set = ThemePalette.tileSet(for: area)
        let pointer = palette.members.hoverTile.composited(over: bar)
        for entry in set {
            let color = palette.members[keyPath: entry.path]
            // A foreground that does not even hold on the part is a bad token of the theme: no tile can help it.
            let onPart = Self.drawnRatio(color, bar)
            guard onPart >= entry.minimum else { continue }
            let needed = min(entry.minimum, onPart * ThemePalette.tileKeeps)
            #expect(Self.drawnRatio(color, pointer) >= needed, "\(entry.path) on the pointer tile \(name)")
        }
        #expect(palette.hover == palette.members.hoverTile.color, "painted pointer tile \(name)")
        if let area, area != .page {
            let selected = palette.members.selectionTile.composited(over: bar)
            #expect(Self.drawnRatio(palette.members.accentText, selected) >= 3, "selected text \(name)")
            for entry in ThemePalette.selectionSet {
                let color = palette.members[keyPath: entry.path]
                let onPart = Self.drawnRatio(color, bar)
                guard onPart >= entry.minimum else { continue }
                let needed = min(entry.minimum, onPart * ThemePalette.tileKeeps)
                #expect(Self.drawnRatio(color, selected) >= needed, "\(entry.path) on the selection \(name)")
            }
            // Drawn only on the selection tile, decided against the tile that is really painted.
            if area == .inspector {
                #expect(
                    Self.drawnRatio(palette.members.inspectorTabIconActive, selected) >= 3,
                    "active tab icon on the selection \(name)")
                #expect(
                    palette.parts.inspectorTabIconActive == palette.members.inspectorTabIconActive.color,
                    Comment(rawValue: name))
            }
            #expect(palette.accentSoft == palette.members.selectionTile.color, "painted selection \(name)")
            #expect(palette.accentText == palette.members.accentText.color, "painted selected text \(name)")
        }
    }

    /// The scenario of the review of the order: the tile of the selection is decided first, the icon of the active tab
    /// (drawn only on it) afterwards. White icon on a light inspector with a gray selection tile and black text.
    @Test func theIconOfTheActiveTabIsDecidedAgainstThePaintedSelectionTile() throws {
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"inspector": {"bg": "#FFFFFF", "fg": "#000000", "tabIconActive": "#FFFFFF"},
               "tree": {"selection": {"bg": "#757575", "fg": "#000000"}}}}}
            """
        let inspector = palette(try Theme(json: Data(json.utf8)), .light).scoped(to: .inspector)
        let tile = inspector.members.selectionTile.composited(over: inspector.base)
        #expect(Self.drawnRatio(inspector.members.inspectorTabIconActive, tile) >= 3)
        // The icon is decided with the tile that is painted: the color of the final palette, not an earlier guess.
        #expect(inspector.parts.inspectorTabIconActive == inspector.members.inspectorTabIconActive.color)
        #expect(inspector.accentSoft == inspector.members.selectionTile.color)
    }

    /// Every popover and sheet opened from the app has a palette of its own (`solidPopover`, or `themedSheet`, which applies
    /// it itself): it does not inherit the colors of the part it opens from (white text of a colored status bar on the
    /// light window of a popover). The ones left out are sheets of the settings window, which has no parts.
    @Test func everyPopoverAndSheetHasAPaletteOfItsOwn() throws {
        let exempt: [String: String] = [
            "AgentSettingsView.swift": "the Add Custom Agent sheet of the settings window",
            "HomePageSettings.swift": "sheet of the settings window, which has its own palette and no part",
            "SecuritySettingsView.swift": "sheet of the settings window",
            "SyncEncryptionViews.swift": "sheets of the settings window",
        ]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Apps/Note62-macOS")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
        var found = 0
        for file in files where exempt[file] == nil {
            let lines = try appSource(file).components(separatedBy: "\n")
            for (index, line) in lines.enumerated() where line.contains(".popover(") || line.contains(".sheet(") {
                found += 1
                let window = lines[index..<min(index + 30, lines.count)].joined(separator: "\n")
                let own = window.contains("solidPopover()") || window.contains("themedSheet()")
                #expect(own, "\(file):\(index + 1) has no palette of its own")
            }
        }
        #expect(found >= 10, "the check found only \(found) popovers and sheets")
    }

    /// Every part x the tokens of the tiles and of the foregrounds that views draw on them, hostile: the pointer, the
    /// selection (`tree.selection.*`), the accent and the tree, black, white and gray, against bars of the parts.
    @Test(arguments: [
        (Appearance.light, "#000000", "#FFFFFF", "#000000"), (Appearance.light, "#000000", "#FFFFFF", "#FFFFFF"),
        (Appearance.light, "#FFFFFF", "#000000", "#757575"), (Appearance.dark, "#FFFFFF", "#000000", "#FFFFFF"),
        (Appearance.dark, "#000000", "#FFFFFF", "#000000"), (Appearance.light, "#808080", "#FFFFFF", "#808080"),
        (Appearance.light, "#808080", "#000000", "#808080"),
    ])
    func everyForegroundHoldsOnTheTileReallyPaintedInEveryPart(
        appearance: Appearance, background: String, foreground: String, token: String
    ) throws {
        for (area, tokens) in Self.coloredAreas {
            let hostile =
                tokens + ", \"hover\": {\"bg\": \"\(token)\"}, \"accent\": \"\(token)\""
                + ", \"tree\": {\"file\": \"\(token)\", \"folder\": \"\(token)\", \"icon\": \"\(token)\","
                + " \"selection\": {\"bg\": \"\(token)\", \"fg\": \"\(token)\"}}"
            let theme = try coloredTheme(hostile, background: background, foreground: foreground, appearance)
            let name = "\(appearance) \(area) \(background)/\(foreground)/\(token)"
            expectTilesHold(palette(theme, appearance).scoped(to: area), area: area, name)
        }
    }

    /// The page, with a task row: the tile of the pointer, against hostile tokens of the pointer, of the date, of the
    /// tag, of the priority and of the accent. Every foreground a row draws holds on the tile as it is.
    @Test(arguments: ["#000000", "#FFFFFF", "#808080"])
    func everyForegroundOfATaskRowHoldsOnTheTileOfThePointer(ink: String) throws {
        for tile in ["#000000", "#FFFFFF", "#808080"] {
            let json = """
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"background": "#FFFFFF", "hover": {"bg": "\(tile)"},
                   "date": {"bg": "\(ink == "#000000" ? "#FFFFFF" : "#000000")", "fg": "\(ink)"},
                   "tag": {"fg": "\(ink)"}, "syntax": {"priority": "\(ink)"}}}}
                """
            let base = palette(try Theme(json: Data(json.utf8)), .light)
            expectTilesHold(base, area: nil, "ink \(ink) tile \(tile)")
            expectTilesHold(base.scoped(to: .page), area: .page, "page ink \(ink) tile \(tile)")
        }
    }

    /// The four scenarios of the review. The links of a task row draw `accentText` on the row, the circle of a done
    /// task is the fill of the accent with its own mark, the rows of the panel read the palette (not another one),
    /// and an explicit text of the selection survives to the painted palette.
    @Test func theScenariosOfTheReviewOfTheTiles() throws {
        // 1. A black pointer tile, the links of the row in the soft accent text: the tile is dropped or derived.
        let black = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"hover": {"bg": "#000000"}}}}
            """
        let page = palette(try Theme(json: Data(black.utf8)), .light)
        let tile = page.members.hoverTile.composited(over: page.base)
        #expect(Self.drawnRatio(page.members.accentText, tile) >= 4.5)
        #expect(Self.drawnRatio(page.members.tag, tile) >= 4.5)
        #expect(page.accentText == page.scoped(to: .page).accentText)
        // 2. The circle of a done task: the fill and the mark are a pair, whatever the accent is.
        for (accent, mark) in [("#FFFFFF", RGBA.black), ("#000000", RGBA.white), ("#1F6FEB", RGBA.white)] {
            let json = """
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"accent": "\(accent)"}}}
                """
            #expect(palette(try Theme(json: Data(json.utf8)), .light).onAccentFill == mark.color, "accent \(accent)")
        }
        // 3. Nothing is repainted by a state: there is no palette of a state in the app.
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Apps/Note62-macOS")
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.path) where file.hasSuffix(".swift") {
            let text = try appSource(file)
            #expect(!text.contains("inState(") && !text.contains("stateChrome("), "\(file) repaints a state")
        }
        // 4. Only the text of the selection set by the theme: it survives, not the blue of the default.
        let red = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"tree": {"selection": {"fg": "#990000"}}}}}
            """
        let sidebar = palette(try Theme(json: Data(red.utf8)), .light).scoped(to: .sidebar)
        let expected = try #require(RGBA(hex: "#990000"))
        #expect(sidebar.members.accentText == expected)
        #expect(sidebar.accentText == expected.color)
    }

    /// The label of the primary button is chosen against the accent as it is drawn, composed over the background: a
    /// transparent white accent on black is a dark gray, so the label is white, not black.
    @Test func theLabelOfTheFillIsChosenAgainstTheComposedAccent() throws {
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["dark"],
             "tokens": {"dark": {"background": "#000000", "accent": "#FFFFFF20"}}}
            """
        let base = palette(try Theme(json: Data(json.utf8)), .dark)
        #expect(base.onAccentFill == RGBA.white.color)
        let fill = try #require(RGBA(hex: "#FFFFFF20")).composited(over: RGBA.black)
        #expect(Self.drawnRatio(RGBA.white, fill) > 1.1)
        #expect(Contrast.ratio(RGBA.white, fill) > Contrast.ratio(RGBA.black, fill))
    }

    /// What the card of the external changes drew before: the text of the panel (white) on "removed" at 50 % over the
    /// panel. On the hostile theme it did not read: the test of the kinds above would fail for it.
    @Test func theHandMadeMixOfTheCardDidNotRead() throws {
        let hostile = try coloredTheme(
            try #require(Self.coloredAreas.first { $0.area == .inspector }).tokens, background: "#5B6270",
            foreground: "#FFFFFF", .light)
        let base = palette(hostile, .light)
        let panel = try #require(base.foregrounds(for: .inspector))
        let removed = try #require(RGBA(hex: "#FDECEC"))
        let old = removed.withAlpha(0.5).composited(over: panel.background)
        #expect(Self.drawnRatio(panel.text, old) < 4.5)
        #expect(Self.drawnRatio(panel.muted, old) < 4.5)
        // Now: the palette of the card is worked out for that color.
        let card = base.scoped(to: .inspector).tintForegrounds(.removed)
        #expect(abs(card.background.red - old.red) < 0.01)
        #expect(Self.drawnRatio(card.text, card.background) >= 4.5)
        #expect(Self.drawnRatio(card.muted, card.background) >= 4.5)
    }

    // MARK: - The ground of a foreground

    /// The members of the palette that are backgrounds or states of the surface itself, not foregrounds.
    private static let notForegrounds: Set<String> = [
        "background", "chrome", "accentSoft", "accentFill", "addedBackground", "removedBackground",
    ]

    /// Every foreground color of the palette has one declared ground; a new foreground without it fails here.
    @Test func everyForegroundOfThePaletteHasADeclaredGround() {
        let colors = Mirror(reflecting: ThemePalette.fallback).children.filter { $0.value is Color }.compactMap(\.label)
        let foregrounds = Set(colors).subtracting(Self.notForegrounds)
        let declared = Set(ThemePalette.foregroundGrounds.keys)
        #expect(foregrounds.subtracting(declared).isEmpty, "no ground: \(foregrounds.subtracting(declared).sorted())")
        #expect(
            declared.subtracting(foregrounds).isEmpty, "not a foreground: \(declared.subtracting(foregrounds).sorted())"
        )
        // The diff colors are for the diff only.
        #expect(ThemePalette.foregroundGrounds["addedText"] == .diffAdded)
        #expect(ThemePalette.foregroundGrounds["removedText"] == .diffRemoved)
        #expect(ThemePalette.foregroundGrounds.filter { $0.value != .diffAdded && $0.value != .diffRemoved }.count > 10)
    }

    /// The state colors read on the page itself, in every built-in theme and in a hostile one whose diff colors
    /// are white on black while the page is white: the "added" text would be white on white there.
    @Test(arguments: Appearance.allCases)
    func theStateColorsReadOnThePageWhateverTheDiffColorsAre(appearance: Appearance) throws {
        let page = appearance == .light ? "#FFFFFF" : "#000000"
        let ink = appearance == .light ? "#000000" : "#FFFFFF"
        let hostile = try Theme(
            json: Data(
                """
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["\(appearance.rawValue)"],
                 "tokens": {"\(appearance.rawValue)": {"background": "\(page)",
                   "diff": {"addedBg": "\(ink)", "addedFg": "\(page)", "removedBg": "\(ink)", "removedFg": "\(page)"}}}}
                """.utf8))
        for theme in Theme.builtIn + [hostile] where theme.supports(appearance) {
            let tokens = try #require(theme.resolved(appearance))
            let background = tokens[.background].withAlpha(1)
            let base = palette(theme, appearance)
            for (name, color) in base.statusRGBA {
                #expect(Self.drawnRatio(color, background) >= 4.5, "\(theme.id) \(appearance) \(name)")
            }
        }
        // Without the state colors the footer of a proposal drew `addedText`, white on the white page.
        let tokens = try #require(hostile.resolved(appearance))
        #expect(Self.drawnRatio(tokens[.diffAddedFG], tokens[.background].withAlpha(1)) < 1.5)
    }

    /// The colors of the diff exist for the diff: no view outside the diff view uses them.
    @Test func theDiffColorsAreNotUsedOutsideTheDiffView() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Apps/Note62-macOS")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
        try #require(!files.isEmpty, "the sources of the app were not found at \(folder.path)")
        let names = ["addedText", "removedText", "addedBackground", "removedBackground"]
        for file in files {
            let text = try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
            let lines = text.components(separatedBy: "\n")
            let diffStart = lines.firstIndex { $0.contains("struct DiffView") }
            for (index, line) in lines.enumerated() where names.contains(where: { line.contains("chrome." + $0) }) {
                let insideDiff = file == "AgentProposalViews.swift" && diffStart.map { index > $0 } == true
                #expect(insideDiff, "\(file):\(index + 1) uses a diff color outside the diff view: \(line)")
            }
        }
    }

    /// A translucent surface color is composed with the page once: the foregrounds are worked out for, and the
    /// surface draws, that one color (50 % black on white is a 50 % gray, not the darker one painted twice).
    @Test func aTranslucentSurfaceIsComposedWithThePageOnce() throws {
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"diff": {"removedBg": "#00000080"}}}}
            """
        let base = palette(try Theme(json: Data(json.utf8)), .light)
        let found = try #require(base.scoped(to: .page).surfaceForegrounds(.diffRemovedBG))
        #expect(abs(found.background.red - 0.5) < 0.01)
        #expect(found.background.alpha == 1)
        expectReadable(found, "translucent")
    }

    /// A surface with a color of its own, black on a light theme: the foregrounds hold on that color.
    @Test(arguments: [(Appearance.light, "#000000"), (Appearance.dark, "#FFFFFF"), (Appearance.light, "#5B6270")])
    func aSurfaceWithItsOwnColorHasForegroundsThatReadOnIt(appearance: Appearance, color: String) throws {
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["\(appearance.rawValue)"],
             "tokens": {"\(appearance.rawValue)": {"agent": {"composerBg": "\(color)"}}}}
            """
        let base = palette(try Theme(json: Data(json.utf8)), appearance)
        let found = try #require(base.scoped(to: .page).surfaceForegrounds(.agentComposerBG))
        expectReadable(found, "\(appearance) \(color)")
        let surface = base.scoped(to: .inspector).onSurface(.agentComposerBG)
        #expect(surface.text == found.text.color && surface.muted == found.muted.color)
        #expect(surface.faint == found.faint.color && surface.border == found.border.color)
        #expect(surface != base.scoped(to: .page))
    }

    /// Over the page background itself (the default of `agent.composerBg`) and in a theme with no colors of its own
    /// nothing changes.
    @Test(arguments: Theme.ofSchemaOne.map(\.id), Appearance.allCases)
    func aSurfaceOnThePageBackgroundKeepsThePagePalette(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        let base = palette(theme, appearance)
        #expect(base.onSurface(.agentComposerBG) == base.scoped(to: .page))
        #expect(base.scoped(to: .sidebar).onSurface(.agentComposerBG) == base.scoped(to: .page))
    }

    /// A card on a black panel is read with the colors of the page, a row drawn straight onto the panel with the
    /// colors of the panel: the two palettes differ, and each holds its contrast on its own background.
    @Test func aCardAndATranscriptRowOnAColoredPanelNeedDifferentPalettes() throws {
        let theme = try coloredTheme(
            ##""inspector": {"bg": "BG", "fg": "FG"}"##, background: "#000000", foreground: "#FFFFFF", .light)
        let base = palette(theme, .light)
        let panel = base.scoped(to: .inspector)
        let card = panel.scoped(to: .page)
        #expect(panel.text != card.text)
        #expect(card.background == base.background)
        let found = try #require(base.foregrounds(for: .inspector))
        #expect(Contrast.ratio(found.text, found.background) >= 4.5)
        let page = try #require(Theme.note62.resolved(.light))
        #expect(Contrast.ratio(page[.text], page[.background]) >= 4.5)
    }

    @Test func theModernThemeKeepsItsOwnPartColors() {
        for appearance in Appearance.allCases {
            let base = palette(.studio, appearance)
            #expect(base.scoped(to: .inspector).parts.inspectorTabIcon == base.parts.inspectorTabIcon)
            #expect(base.scoped(to: .sidebar).parts.treeIcon == base.parts.treeIcon)
        }
    }

    /// Berlin colors its parts and its own colors already hold: the rule changes none of them.
    @Test(arguments: Appearance.allCases)
    func theModernThemeKeepsItsOwnForegroundsInEveryPart(appearance: Appearance) {
        let base = palette(.studio, appearance)
        for area in Self.areas {
            guard let found = base.foregrounds(for: area) else { continue }
            let scoped = base.scoped(to: area)
            #expect(Contrast.ratio(found.text, found.background) >= 4.5, "\(appearance) \(area) text")
            #expect(Contrast.ratio(found.muted, found.background) >= 3, "\(appearance) \(area) muted")
            #expect(scoped.text == found.text.color, "\(appearance) \(area) palette")
        }
    }
}

private enum PartKeyGroup { case text, icon }

extension ThemePalette.PartKey {
    fileprivate var group: PartKeyGroup {
        switch self {
        case .treeFolder, .treeFile, .noteBarText: .text
        default: .icon
        }
    }
}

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
        .rail, .sidebar, .tabBar, .activeTab, .noteBar, .inspector, .statusBar,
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
            #expect(scoped.accent == found.accent.color && scoped.accentText == found.accentText.color)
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
        "uiFont", "priority", "tag", "addedBackground", "addedText", "removedBackground", "removedText",
        // The tokens the views read directly: `adjustedParts`, checked below.
        "parts",
        // The inner state of the palette.
        "areas", "resolved", "defined", "isDark", "origin", "baseColor", "statusRGBA", "members", "states",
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
            #expect(Self.areas.filter { base.isColored($0) }.count == 1, "only \(area)")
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
        .rail: nil, .sidebar: nil, .tabBar: nil, .activeTab: .tabBar, .noteBar: nil, .inspector: nil,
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
        for area in ["rail", "sidebar", "inspector", "statusBar"] {
            #expect(window.contains(".chromeArea(.\(area))"), "\(area) is a part of the window")
        }
        #expect(try appSource("NoteDetailView.swift").contains(".chromeArea(.tabBar)"))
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
            case .rail, .sidebar, .tabBar, .statusBar: #expect(painted.chrome == painted.areaBackground, "\(area)")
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
        #expect(try appSource("ChromePalette.swift").contains(".background(scoped.areaBackground)"))
        // The tab and the bar of the note are parts of the palettes of the window: they paint `areaBackground`.
        #expect(try appSource("TabBarView.swift").contains("fill(chrome.areaBackground)"))
        #expect(try appSource("NoteBarView.swift").contains(".background(chrome.areaBackground)"))
        // The other places that paint `chrome.chrome` are windows, sheets, popovers and the page, not parts.
        let allowed: Set<String> = [
            "ConflictsWindow", "EmptyWindowView", "DuePopover", "HomePageSettings", "NewItemSheet", "PalettePanel",
            "NewVaultSheet", "SettingsView", "TaskViewPanel", "UndoToast", "ViewTableView", "ViewQueryEditorView",
            "ViewNameSheets", "ViewKanbanView", "ViewCalendarView",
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
                #expect(
                    tokens.effectiveBackground(of: pair) == expected, "\(theme.id) \(appearance) \(pair.foreground)")
            }
        }
    }

    /// The state backgrounds (the pointer, the selection) of every part, with the foreground drawn on them, against
    /// hostile global tokens: one that blends with the foreground of a part and contrasts with the background of
    /// another. When no foreground holds on the tile of the theme, a tile derived for the part is used.
    @Test(arguments: [
        (Appearance.light, "#000000", "#FFFFFF", "#FFFFFF"), (Appearance.light, "#FFFFFF", "#000000", "#FFFFFF"),
        (Appearance.dark, "#FFFFFF", "#000000", "#000000"), (Appearance.dark, "#000000", "#FFFFFF", "#000000"),
        (Appearance.light, "#808080", "#FFFFFF", "#808080"), (Appearance.light, "#808080", "#000000", "#808080"),
    ])
    func everyStateBackgroundOfEveryPartKeepsItsForegroundReadable(
        appearance: Appearance, background: String, foreground: String, state: String
    ) throws {
        for (area, tokens) in Self.coloredAreas {
            let hostile =
                tokens + ", \"hover\": {\"bg\": \"\(state)\"}"
                + ", \"tree\": {\"selection\": {\"bg\": \"\(state)\", \"fg\": \"\(state)\"}}"
            let theme = try coloredTheme(hostile, background: background, foreground: foreground, appearance)
            let base = palette(theme, appearance)
            let found = try #require(base.foregrounds(for: area), "\(area)")
            let name = "\(appearance) \(area) bg \(background) fg \(foreground) state \(state)"
            expectReadable(found, name)
            // The foreground of the pointer and of the selection holds on its tile, as it is drawn on the part.
            let pointer = found.hover.composited(over: found.background)
            #expect(Self.drawnRatio(found.text, pointer) >= 4.5, "text on the pointer tile \(name)")
            let selected = found.selection.composited(over: found.background)
            #expect(Self.drawnRatio(found.accentText, selected) >= 3, "selected \(name)")
            // The palette gives the views the same state colors.
            let scoped = base.scoped(to: area)
            #expect(scoped.hover == found.hover.color && scoped.accentSoft == found.selection.color, "\(name)")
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

    // MARK: - The foregrounds drawn in a state

    private static var generalMembers: [WritableKeyPath<ThemePalette.Members, RGBA>] {
        [
            \.text, \.muted, \.faint, \.accent, \.danger, \.dangerText, \.success, \.warning,
        ]
    }

    /// Every foreground a row draws in a state is one that holds on the tile of the state and on the part itself.
    private func expectStateReadable(_ palette: ThemePalette, _ name: String) {
        for (state, tile) in [
            ("hover", palette.members.hoverTile), ("selected", palette.members.selectionTile),
        ] {
            let row = palette.inState(selected: state == "selected", hovering: state == "hover")
            let bar = palette.base
            let onTile = tile.composited(over: bar)
            for entry in ThemePalette.Members.minimums where state == "selected" || entry.path != \.accentText {
                let color = row.members[keyPath: entry.path]
                #expect(Self.drawnRatio(color, onTile) >= entry.minimum, "\(entry.path) on \(state) tile \(name)")
                // Under the pointer the row stays on the part: its foregrounds hold there too (not the ones of another part).
                if state == "hover" && Self.generalMembers.contains(entry.path) {
                    #expect(Self.drawnRatio(color, bar) >= entry.minimum, "\(entry.path) on the part \(state) \(name)")
                }
            }
        }
    }

    /// The table of the foregrounds of a state covers every foreground the palette keeps as a number: a new member
    /// of `Members` that is not in the table fails here, and so does the palette of a state that does not use it.
    @Test func theStateTableCoversEveryForegroundOfTheMembers() {
        let labels = Set(Mirror(reflecting: palette(.note62, .light).members).children.compactMap(\.label))
        let tiles: Set<String> = ["hoverTile", "selectionTile"]
        #expect(ThemePalette.Members.minimums.count == labels.subtracting(tiles).count)
        // And the colors of a state palette are those members.
        let row = palette(.note62, .light).inState(selected: true)
        #expect(row.text == row.members.text.color && row.parts.treeFile == row.members.treeFile.color)
    }

    /// The scenario of the review: a black sidebar with white text, and the name of a file, the muted text and the
    /// pointer tile all the same gray: the white text holds on the tile, the name and the icons do not.
    @Test func theNameOfAFileAndTheIconsOfAHeaderReadOnThePointerTile() throws {
        let json = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"sidebar": {"bg": "#000000", "fg": "#FFFFFF", "muted": "#757575"},
               "tree": {"file": "#757575"}, "hover": {"bg": "#757575"}}}}
            """
        let base = palette(try Theme(json: Data(json.utf8)), .light).scoped(to: .sidebar)
        let row = base.inState(hovering: true)
        let tile = base.members.hoverTile.composited(over: base.base)
        #expect(Self.drawnRatio(row.members.treeFile, tile) >= 4.5)
        #expect(Self.drawnRatio(row.members.muted, tile) >= 3)
        #expect(Self.drawnRatio(row.members.text, tile) >= 4.5)
        // The tile of the theme (the same gray as the name) would have hidden the name: the base name on it is 1 : 1,
        // so the part gets a tile derived for it.
        let themeTile = try #require(RGBA(hex: "#757575"))
        #expect(Self.drawnRatio(base.members.treeFile, themeTile) < 1.5)
        #expect(base.members.hoverTile != themeTile)
        #expect(row.parts.treeFile != base.parts.treeFile)
    }

    /// A view that draws the tile of a state (`chrome.hover`, `chrome.accentSoft` as a selection) takes the foregrounds
    /// from the palette of the state (`inState`) and puts it in the environment (`stateChrome`), not a local copy. Windows with their own palette and the fields of the page are not rows of a part.
    @Test func everyViewThatDrawsAStateTileUsesThePaletteOfTheState() throws {
        let exempt: Set<String> = [
            "ConflictsWindow.swift", "PropertiesPanel.swift", "SettingsView.swift", "AgentSettingsView.swift",
            "AgentPanelView.swift", "AgentComposerImages.swift", "IndexingStatus.swift", "ViewTableView.swift",
        ]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Apps/Note62-macOS")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".swift") }
        for file in files where !exempt.contains(file) {
            let text = try appSource(file)
            let drawsTile = text.contains("? chrome.hover") || text.contains("chrome.hover : .clear")
            if drawsTile {
                #expect(text.contains(".inState("), "\(file) draws a state tile with the base foregrounds")
                // The palette of the state goes to the whole subtree through the modifier of the environment.
                #expect(
                    text.contains(".stateChrome("), "\(file) does not put the palette of the state in the environment")
            }
            // No view shadows `chrome` locally: the helper properties and the child views would read another palette.
            #expect(!text.contains("let chrome = chrome."), "\(file) shadows the palette of the environment")
        }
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
        "agentUserBackground", "agentComposerBackground", "agentComposerBorder",
    ]
    private static let exemptColors: [String: String] = [
        "treeDimFolder": "dimmed on purpose and only when the theme sets it"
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

    /// The soft accent text is a pair with its chip: in every state it holds on the chip, not on the tile of the row
    /// (the date chip draws it on `accentSoft`), whatever the tokens of the date, the tag, the priority and the tile.
    @Test(arguments: ["#000000", "#FFFFFF", "#808080"])
    func theChipTagAndPriorityHoldWhateverTheirTokensAre(ink: String) throws {
        for state in ["#000000", "#FFFFFF", "#808080"] {
            let json = """
                {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {"background": "#FFFFFF", "hover": {"bg": "\(state)"},
                   "date": {"bg": "\(ink == "#000000" ? "#FFFFFF" : "#000000")", "fg": "\(ink)"},
                   "tag": {"fg": "\(ink)"}, "syntax": {"priority": "\(ink)"}}}}
                """
            let base = palette(try Theme(json: Data(json.utf8)), .light)
            let name = "ink \(ink) tile \(state)"
            let bar = base.base
            for (label, row) in [("base", base), ("hover", base.inState(hovering: true))] {
                // The pair on its own chip, in every state.
                let chip = row.members.selectionTile.composited(over: bar)
                #expect(Self.drawnRatio(row.members.accentText, chip) >= 4.5, "chip text \(label) \(name)")
            }
            // The tag and the priority are drawn on the row: they hold on the tile.
            let hover = base.inState(hovering: true)
            let tile = hover.members.hoverTile.composited(over: bar)
            #expect(Self.drawnRatio(hover.members.tag, tile) >= 4.5, "tag \(name)")
            #expect(Self.drawnRatio(hover.members.priority, tile) >= 4.5, "priority \(name)")
        }
    }

    /// The two scenarios of the review: a black tile with a white chip and black date text (the date was made white by
    /// the black tile: white on the white chip), and a black tile with a black tag and a black priority.
    @Test func theScenariosOfTheReviewOfTheChipAndOfTheTag() throws {
        let chipJSON = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"hover": {"bg": "#000000"}, "date": {"bg": "#FFFFFF", "fg": "#000000"}}}}
            """
        let chipRow = palette(try Theme(json: Data(chipJSON.utf8)), .light).inState(hovering: true)
        let chip = chipRow.members.selectionTile.composited(over: chipRow.base)
        #expect(Self.drawnRatio(chipRow.members.accentText, chip) >= 4.5)
        let tagJSON = """
            {"id": "parts", "name": "Parts", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {"hover": {"bg": "#000000"}, "tag": {"fg": "#000000"},
               "syntax": {"priority": "#000000"}}}}
            """
        let tagRow = palette(try Theme(json: Data(tagJSON.utf8)), .light).inState(hovering: true)
        let tile = tagRow.members.hoverTile.composited(over: tagRow.base)
        #expect(Self.drawnRatio(tagRow.members.tag, tile) >= 4.5)
        #expect(Self.drawnRatio(tagRow.members.priority, tile) >= 4.5)
        #expect(tagRow.tag != palette(try Theme(json: Data(tagJSON.utf8)), .light).tag)
    }

    /// Every part x both states x hostile global state tokens.
    @Test(arguments: [
        (Appearance.light, "#000000", "#FFFFFF", "#757575"), (Appearance.light, "#FFFFFF", "#000000", "#757575"),
        (Appearance.dark, "#FFFFFF", "#000000", "#FFFFFF"), (Appearance.dark, "#000000", "#FFFFFF", "#000000"),
        (Appearance.light, "#808080", "#FFFFFF", "#808080"),
    ])
    func everyForegroundInEveryStateOfEveryPartHolds(
        appearance: Appearance, background: String, foreground: String, state: String
    ) throws {
        for (area, tokens) in Self.coloredAreas {
            let hostile =
                tokens + ", \"hover\": {\"bg\": \"\(state)\"}"
                + ", \"tree\": {\"file\": \"\(state)\", \"folder\": \"\(state)\", \"icon\": \"\(state)\","
                + " \"selection\": {\"bg\": \"\(state)\", \"fg\": \"\(state)\"}}"
            let theme = try coloredTheme(hostile, background: background, foreground: foreground, appearance)
            expectStateReadable(
                palette(theme, appearance).scoped(to: area),
                "\(appearance) \(area) \(background)/\(foreground)/\(state)")
        }
    }

    /// What the card of the external changes drew before: the text of the panel (white) on "removed" at 50 % over the
    /// panel. On the hostile theme it did not read: the test of the kinds above would fail for it.
    @Test func theHandMadeMixOfTheCardDidNotRead() throws {
        let hostile = try coloredTheme(
            Self.coloredAreas[5].tokens, background: "#5B6270", foreground: "#FFFFFF", .light)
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
    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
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

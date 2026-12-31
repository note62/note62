import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import SharedUI
@testable import ThemeKit

/// The looks of the status bar a theme chooses from (`style.statusBar`, #1646).
@Suite struct StatusBarLookTests {
    private func active(_ theme: Theme, _ appearance: Appearance = .light) -> ActiveTheme {
        ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:])
    }

    private func palettes(_ theme: Theme, _ appearance: Appearance = .light) -> WindowPalettes {
        WindowPalettes(app: active(theme, appearance), surface: active(theme, appearance))
    }

    private func theme(_ tokens: String) throws -> Theme {
        let json =
            "{\"id\": \"test\", \"name\": \"Test\", \"version\": \"1.0.0\", \"appearances\": [\"light\"], "
            + "\"tokens\": {\"light\": {\(tokens)}}}"
        return try Theme(json: Data(json.utf8))
    }

    /// The five themes of the app keep the one band under everything, painted as before.
    @Test(arguments: Theme.ofSchemaOne.map(\.id), Appearance.allCases)
    func theExistingThemesKeepOneBand(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        guard theme.supports(appearance) else { return }
        let frame = palettes(theme, appearance).frame
        #expect(frame.style.statusBar == .full)
        #expect(!frame.style.statusBar.ribbonReachesBottom)
        for area in ThemePalette.Area.allCases {
            #expect(!frame.gradientRunsUnderStatusBar(area, look: frame.style.statusBar), "\(area)")
        }
        let band = frame.scoped(to: .statusBar)
        #expect(band.style == frame.style)
        #expect(band.fill(of: .statusBar, inside: frame) == .solid(band.areaBackground))
    }

    @Test func theBarLeavesRoomUnderTheRibbonOnlyInTheFullLook() {
        for look in ThemeStyle.StatusBar.allCases {
            let panels = StatusBarPanels(look: look, ribbon: 64, sidebar: 240, inspector: nil)
            #expect(panels.ribbon == (look == .full ? 64 : 0), "\(look)")
            // The parts and the widths of the panels are the same in every look.
            #expect(panels.sidebar == 240 && panels.center == [.content, .agent], "\(look)")
        }
    }

    // MARK: Panels

    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func everyPartHasTheBackgroundOfItsPanelAndReads(id: String, appearance: Appearance) throws {
        let theme = try #require(Theme.builtIn.first { $0.id == id })
        guard theme.supports(appearance) else { return }
        let palettes = palettes(theme, appearance)
        for (part, panel) in [
            (StatusBarPart.vault, palettes.frame.scoped(to: .sidebar)),
            (.content, palettes.palette(for: .noteBar(.note))), (.agent, palettes.frame.scoped(to: .inspector)),
        ] {
            let palette = palettes.palette(for: .statusBarPart(part, .note))
            let name = "\(id) \(appearance) \(part)"
            #expect(palette.areaBackground == panel.areaBackground, "\(name)")
            #expect(palette.text == panel.text && palette.hover == panel.hover, "\(name)")
            let grounds =
                part == .content ? [panel.base] : panel.resolved.backgrounds(of: try #require(part.area.windowArea))
            #expect(ThemePalette.worstRatio(palette.members.muted, on: grounds) >= 4.5, "\(name)")
            // The text of the items that can be clicked too, not only their icons.
            #expect(ThemePalette.worstRatio(palette.members.statusBarIcon, on: grounds) >= 4.5, "\(name)")
            #expect(palette.muted == palette.members.muted.color, "\(name)")
        }
    }

    @Test func thePartsDoNotUseTheTokensOfTheStatusBar() throws {
        let plain = palettes(try theme(""))
        let colored = palettes(
            try theme(##""statusBar": {"bg": "#7A0019", "fg": "#FFFFFF", "icon": "#FFE100"}"##))
        for part in StatusBarPart.allCases {
            let palette = colored.palette(for: .statusBarPart(part, .note))
            let expected = plain.palette(for: .statusBarPart(part, .note))
            #expect(palette.areaBackground == expected.areaBackground, "\(part)")
            #expect(palette.muted == expected.muted, "\(part)")
            #expect(palette.parts.statusBarIcon == expected.parts.statusBarIcon, "\(part)")
        }
    }

    /// A panel may keep its muted color for icons (3 : 1), the bar writes text in it.
    @Test func aMutedColorForIconsOnlyIsNotUsedForText() throws {
        let palettes = palettes(
            try theme(##""sidebar": {"bg": "#FFFFFF", "fg": "#101010", "muted": "#8A8A8A"}"##))
        let palette = palettes.palette(for: .statusBarPart(.vault, .note))
        #expect(palette.muted == palette.text)
        #expect(palette.parts.statusBarIcon == palette.text)
    }

    /// A dark window with a light page: the middle belongs to the page, unless it shows an attachment.
    @Test func theMiddleFollowsTheNoteSurface() {
        let palettes = WindowPalettes(app: active(.note62, .dark), surface: active(.note62, .light))
        func background(_ part: StatusBarPart, _ content: ColumnContent) -> Color {
            palettes.palette(for: .statusBarPart(part, content)).areaBackground
        }
        #expect(background(.content, .note) == palettes.page.areaBackground)
        #expect(background(.content, .attachment) == palettes.frame.areaBackground)
        #expect(background(.vault, .note) == palettes.frame.scoped(to: .sidebar).areaBackground)
        #expect(background(.agent, .note) == palettes.frame.scoped(to: .inspector).areaBackground)
    }

    // MARK: Gradients

    @Test func theGradientOfTheLeftPanelGoesOnBesideTheRibbon() {
        let ocean = palettes(.ocean).frame
        #expect(!ocean.gradientRunsUnderStatusBar(.sidebar, look: .full))
        #expect(ocean.gradientRunsUnderStatusBar(.sidebar, look: .besideRibbon))
        #expect(ocean.gradientRunsUnderStatusBar(.sidebar, look: .panels))
        #expect(!ocean.gradientRunsUnderStatusBar(.inspector, look: .panels))
        #expect(!palettes(.note62).frame.gradientRunsUnderStatusBar(.sidebar, look: .panels))
    }

    /// The right panel has nothing beside it, so its gradient goes on only where the bar has its colors. Its text has
    /// to read on the bottom of the gradient, which is what lies behind it.
    @Test func theGradientOfTheRightPanelGoesOnUnderItsPart() throws {
        let json =
            ##"{"id": "test", "name": "Test", "version": "1.0.0", "schemaVersion": 2, "appearances": ["light"], "##
            + ##""style": {"statusBar": "panels"}, "tokens": {"light": {"textMuted": "#6A6A6A", "##
            + ##""inspector": {"bg": "#FFFFFF", "bgEnd": "#B8B8B8", "fg": "#101010"}}}}"##
        let theme = try ThemeParser.parse(Data(json.utf8), base: .note62, latest: Theme.builtInSchemaVersion)
        let palettes = palettes(theme)
        #expect(palettes.frame.style.statusBar == .panels)
        #expect(palettes.frame.gradientRunsUnderStatusBar(.inspector, look: .panels))
        #expect(!palettes.frame.gradientRunsUnderStatusBar(.inspector, look: .besideRibbon))
        let palette = palettes.palette(for: .statusBarPart(.agent, .note))
        #expect(palette.statusBarFill(of: .agent) == .clear)
        let grounds = palettes.frame.resolved.backgrounds(of: .inspector)
        #expect(grounds.count == 3)
        #expect(ThemePalette.worstRatio(palette.members.muted, on: grounds) >= 4.5)
        #expect(palette.parts.statusBarIcon == palette.muted)
    }

    @Test func onlyThePartUnderTheSidebarShowsTheGradient() {
        let ocean = palettes(.ocean)
        for part in StatusBarPart.allCases {
            let palette = ocean.palette(for: .statusBarPart(part, .note))
            #expect(palette.statusBarFill(of: part) == (part == .vault ? .clear : .solid(palette.areaBackground)))
            let flat = palettes(.note62).palette(for: .statusBarPart(part, .note))
            #expect(flat.statusBarFill(of: part) == .solid(flat.areaBackground))
        }
    }
}

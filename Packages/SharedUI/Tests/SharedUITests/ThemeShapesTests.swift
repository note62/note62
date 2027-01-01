import Foundation
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// The shapes of a theme in the lists, the tabs and the lines of the window (`style`, docs/14, #1648).
@MainActor
@Suite struct ThemeShapesTests {
    private static func palette(
        _ theme: Theme, _ appearance: Appearance = .light, _ change: (inout ThemeStyle) -> Void = { _ in }
    ) -> ThemePalette {
        var palette = ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:]))
        change(&palette.style)
        return palette
    }

    private static func theme(_ tokens: String) throws -> Theme {
        try Theme(
            json: Data(
                """
                {"id": "shapes", "name": "Shapes", "version": "1.0.0", "appearances": ["light"],
                 "tokens": {"light": {\(tokens)}}}
                """.utf8))
    }

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// The view as rows of pixels (red, green, blue, alpha), one per point.
    private func pixels(_ view: some View, width: Int, height: Int) throws -> [[[UInt8]]] {
        let renderer = ImageRenderer(content: view.frame(width: CGFloat(width), height: CGFloat(height)))
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(
            CGContext(
                data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (0..<height).map { row in
            (0..<width).map { column in
                let start = (row * width + column) * 4
                return Array(bytes[start..<start + 4])
            }
        }
    }

    // MARK: - The five themes

    @Test func theThemesOfTheAppKeepTheirLook() {
        for theme in Theme.ofSchemaOne {
            for appearance in Appearance.allCases where theme.supports(appearance) {
                let frame = Self.palette(theme, appearance)
                #expect(frame.style == .standard)
                for area in ThemePalette.Area.allCases { #expect(frame.scoped(to: area).style == .standard) }
                #expect(frame.style.rowHeight == 24)
                #expect(frame.style.twoLineRowHeight == 36)
                // The active tab is the sheet of the page.
                let palettes = WindowPalettes(frame: frame, page: frame)
                #expect(palettes.palette(for: .activeTab(.note)) == frame.scoped(to: .activeTab, over: frame))
            }
        }
    }

    /// The tile of the standard style is the one every list drew by hand.
    @Test func theStandardTileIsTheOldOne() throws {
        let palette = Self.palette(.ocean).scoped(to: .sidebar)
        for (selected, hovered, color) in [
            (true, false, palette.accentSoft), (true, true, palette.accentSoft), (false, true, palette.hover),
            (false, false, Color.clear),
        ] {
            let old = RoundedRectangle(cornerRadius: 6).fill(color).padding(.horizontal, 6)
            let new = RowTile(isSelected: selected, isHovered: hovered, palette: palette).padding(.horizontal, 6)
            #expect(try pixels(new, width: 60, height: 24) == pixels(old, width: 60, height: 24))
        }
    }

    // MARK: - The selected row

    @Test func theStripeStandsAtTheLeadingEdgeOfTheTile() throws {
        let palette = Self.palette(.note62) { $0.selection = .stripe }
        let row = try pixels(
            RowTile(isSelected: true, palette: palette).padding(.horizontal, 6), width: 60, height: 24)[12]
        #expect(row[5][3] == 0)
        #expect(row[6] == row[8], "the stripe is 3 pt wide")
        #expect(row[8] != row[9])
        #expect(row[9] == row[53])
        #expect(row[54][3] == 0)
        // Only the selected row has it.
        let hovered = RowTile(isSelected: false, isHovered: true, palette: palette)
        let tile = RowTile(isSelected: false, isHovered: true, palette: Self.palette(.note62))
        #expect(try pixels(hovered, width: 60, height: 24) == pixels(tile, width: 60, height: 24))
    }

    @Test func theFullSelectionRunsAcrossThePanel() throws {
        let palette = Self.palette(.note62) { $0.selection = .full }
        let image = try pixels(
            RowTile(isSelected: true, palette: palette).padding(.horizontal, 6), width: 60, height: 24)
        let color = image[12][30]
        #expect(color[3] > 0)
        #expect(image.allSatisfy { $0.allSatisfy { $0 == color } })
    }

    // MARK: - The tile of the ribbon

    /// With and without labels; the height of the item does not change.
    @Test(arguments: [true, false]) func theFullItemRunsAcrossTheRibbon(showsLabels: Bool) throws {
        let boston = Self.palette(.boston)
        let usual = Self.palette(.boston) { $0.ribbon.item = .tile }
        let metrics = RibbonMetrics(showsLabels: showsLabels, style: boston.style)
        let size = metrics.itemSize
        #expect(size == RibbonMetrics(showsLabels: showsLabels, style: usual.style).itemSize)
        func image(_ palette: ThemePalette) throws -> [[[UInt8]]] {
            try pixels(
                RibbonTile(.red, palette: palette, radius: 7, inset: metrics.tileInset)
                    .frame(width: size.width, height: size.height),
                width: Int(metrics.width), height: Int(size.height) + 2)
        }
        let full = try image(boston)
        let color = full[10][Int(metrics.width) / 2]
        #expect(color[3] == 255)
        #expect(full.dropFirst().dropLast().allSatisfy { $0.allSatisfy { $0 == color } })
        #expect(full[0].allSatisfy { $0[3] == 0 } && full[full.count - 1].allSatisfy { $0[3] == 0 })
        let tile = try image(usual)
        #expect(tile[10][0][3] == 0 && tile[10][Int(metrics.tileInset)] == color)
        #expect(tile[1][Int(metrics.tileInset)][3] < 255, "the corner is round")
    }

    /// The stripe shows on its tile in every theme and part (3 : 1), also when the theme picks a color that does not.
    @Test func theStripeIsVisible() throws {
        var palettes = Theme.builtIn.flatMap { theme in
            Appearance.allCases.filter(theme.supports).map { Self.palette(theme, $0) }
        }
        palettes.append(
            Self.palette(
                try Self.theme(
                    """
                    "accent": "#FFE9A0", "tree": {"selection": {"bg": "#FFEFC0", "fg": "#402000"}}
                    """)))
        for frame in palettes {
            for palette in [frame, frame.scoped(to: .sidebar), frame.scoped(to: .inspector)] {
                let grounds = palette.paintsGradient ? palette.resolved.backgrounds(of: .sidebar) : [palette.base]
                for ground in grounds {
                    let tile = palette.members.selectionTile.composited(over: ground)
                    #expect(Contrast.ratio(palette.selectionStripeRGBA.composited(over: tile), tile) >= 3)
                }
            }
        }
    }

    /// A row with a fill of its own (the palettes of commands) measures the stripe against that fill.
    @Test func theStripeShowsOnAFillOfItsOwn() throws {
        var palette = Self.palette(try Self.theme(##""accent": "#0000FF""##))
        palette.style.selection = .stripe
        func stripe(on fill: Color) throws -> [UInt8] {
            let row = RowTile(isSelected: true, palette: palette, selection: .init(fill, over: .white))
            return try pixels(row, width: 40, height: 24)[12][1]
        }
        // Unset, the stripe is the accent: it stays where it shows and gives way to the text where it would be lost.
        #expect(try stripe(on: Color.yellow.opacity(0.2)) == [0, 0, 255, 255])
        #expect(try stripe(on: Color(.sRGB, red: 0, green: 0, blue: 0.9)) != [0, 0, 255, 255])
    }

    /// No list draws its selected row by hand.
    @Test func everyListDrawsItsSelectionWithTheTile() throws {
        let lists = [
            "SidebarView", "SidebarSections", "FavoritesSection", "RecentSection", "SavedViewsSection", "HabitRows",
            "ConflictsWindow", "PalettePanel", "SettingsView",
        ].map { "Apps/Note62-macOS/\($0).swift" }
        let shared = [
            "Apps/Note62-iOS/Components.swift", "Apps/Note62-iOS/RowLine.swift",
            "Packages/SharedUI/Sources/SharedUI/Journals/JournalSidebarList.swift",
        ]
        for file in lists + shared {
            let text = try source(file)
            #expect(text.contains("RowTile("), "\(file)")
            #expect(!text.contains(".accentSoft"), "\(file)")
        }
    }

    // MARK: - The height of the rows

    /// Rows of the left panel of the Mac take the height of the theme, no view of the iPhone and the iPad does.
    @Test func onlyTheMacUsesTheRowHeight() throws {
        for file in ["SidebarView", "SidebarSections", "SavedViewsSection", "HabitRows"] {
            #expect(try source("Apps/Note62-macOS/\(file).swift").contains("chrome.style.rowHeight"), "\(file)")
        }
        for file in ["FavoritesSection", "RecentSection"] {
            #expect(try source("Apps/Note62-macOS/\(file).swift").contains("chrome.style.twoLineRowHeight"), "\(file)")
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("Apps/Note62-iOS")
        let files = try #require(FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil))
        var count = 0
        for case let url as URL in files where url.pathExtension == "swift" {
            count += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(!text.contains("style.rowHeight"), "\(url.lastPathComponent)")
        }
        #expect(count > 50)
    }

    // MARK: - Tabs

    @Test func theUnderlinedTabLiesOnTheBar() throws {
        var frame = Self.palette(
            try Self.theme(##""tabBar": {"bg": "#D3F1ED"}, "tab": {"active": {"bg": "#FF0000"}}"##))
        frame.style.tab = .underline
        let palettes = WindowPalettes(frame: frame, page: Self.palette(.note62, .dark))
        let tab = palettes.palette(for: .activeTab(.note))
        #expect(tab == frame.scoped(to: .tabBar))
        #expect(tab.tabUnderline == tab.accent, "a theme without an indicator still marks the tab")
        let own = Self.palette(try Self.theme(##""tab": {"active": {"indicator": "#07837A"}}"##))
        #expect(own.scoped(to: .tabBar).tabUnderline == RGBA(hex: "#07837A")?.color)
    }

    @Test func thePillHasTheColorsOfTheSelectedRowAndReads() {
        for theme in Theme.builtIn {
            for appearance in Appearance.allCases where theme.supports(appearance) {
                let frame = Self.palette(theme, appearance) { $0.tab = .pill }
                let tab = WindowPalettes(frame: frame, page: frame).palette(for: .activeTab(.note))
                let bar = frame.scoped(to: .tabBar).base
                #expect(tab.base == frame.resolved[.treeSelectionBG].composited(over: bar), "\(theme.id)")
                #expect(Contrast.ratio(tab.members.text.composited(over: tab.base), tab.base) >= 4.5, "\(theme.id)")
                #expect(Contrast.ratio(tab.members.muted.composited(over: tab.base), tab.base) >= 4.5, "\(theme.id)")
            }
        }
    }

    // MARK: - Lines

    @Test func theLinesOfTheWindow() {
        func thickness(_ lines: ThemeStyle.Lines, _ increased: Bool = false) -> CGFloat {
            WindowLine.thickness(lines, increasedContrast: increased, displayScale: 2)
        }
        #expect(thickness(.none) == 0)
        #expect(thickness(.hairline) == ThinDivider.thickness(displayScale: 2))
        #expect(thickness(.strong) == 1)
        // Increase Contrast always draws the lines.
        #expect(thickness(.none, true) == thickness(.hairline))
        #expect(thickness(.hairline, true) == thickness(.hairline))
        #expect(thickness(.strong, true) == 1)
    }

    @Test func aThemeWithoutLinesDrawsNoneBetweenTheParts() throws {
        func rows(_ lines: ThemeStyle.Lines) throws -> [[[UInt8]]] {
            let palette = Self.palette(.note62) { $0.lines = lines }
            return try pixels(
                Color.white.overlay(alignment: .top) { WindowLine(palette: palette) }, width: 10, height: 4)
        }
        let without = try rows(.none)
        #expect(without[0] == without[2])
        for lines in [ThemeStyle.Lines.hairline, .strong] {
            let image = try rows(lines)
            #expect(image[0] != image[2], "\(lines)")
            #expect(image[1] == image[2], "\(lines)")
        }
    }

    /// The parts of the window take the lines of the theme; the grids and tables keep theirs.
    @Test func thePartsOfTheWindowUseTheLinesOfTheTheme() throws {
        let mac = [
            "RibbonView", "PanelDivider", "SidebarLayerView", "SidebarView", "InspectorPanel", "AgentPanelView",
            "TabBarView", "StatusBarView",
        ].map { "Apps/Note62-macOS/\($0).swift" }
        let mobile = ["FlatBars", "PlaceBar", "PlaceMenu", "TabletColumns", "TabletRail"].map {
            "Apps/Note62-iOS/\($0).swift"
        }
        for file in mac + mobile { #expect(try source(file).contains("WindowLine("), "\(file)") }
        for file in ["ViewTableView", "ViewCalendarView"] {
            #expect(!(try source("Apps/Note62-macOS/\(file).swift")).contains("WindowLine("), "\(file)")
        }
    }
}

import Foundation
import SwiftUI
import Testing

@testable import SharedUI
@testable import ThemeKit

/// A theme of schema 2 that loads, with every optional color set to the same one (#1654): whatever the color is, the
/// app draws no text and no control with it that could not be seen.
@Suite struct HostileThemeTests {
    private static let colors = ["#FFFFFF", "#000000", "#7A7A7A", "#FF00FF", "#00000000", "#FFFFFF80"]

    private func theme(_ color: String, item: String, _ appearance: Appearance) throws -> Theme {
        var tokens: [String: Any] = [:]
        func set(_ path: ArraySlice<Substring>, in object: [String: Any]) -> [String: Any] {
            var object = object
            let key = String(path[path.startIndex])
            let rest = path.dropFirst()
            object[key] = rest.isEmpty ? color : set(rest, in: object[key] as? [String: Any] ?? [:])
            return object
        }
        for token in ColorToken.allCases where token.isWindowPart {
            tokens = set(token.rawValue.split(separator: ".")[...], in: tokens)
        }
        let json: [String: Any] = [
            "schemaVersion": 2, "id": "hostile", "name": "Hostile", "version": "1",
            "appearances": [appearance.rawValue],
            "tokens": [appearance.rawValue: tokens], "style": ["ribbon": ["item": item], "newButton": "filled"],
        ]
        return try Theme(json: JSONSerialization.data(withJSONObject: json))
    }

    @Test(arguments: colors, Appearance.allCases)
    func nothingIsDrawnThatCannotBeRead(color: String, appearance: Appearance) throws {
        func expect(_ color: RGBA, on ground: RGBA, _ minimum: Double, _ name: String) {
            let ratio = Contrast.ratio(color.composited(over: ground), ground)
            #expect(ratio >= minimum, "\(name): \(ratio)")
        }
        func check(_ palette: ThemePalette, _ name: String) {
            let base = palette.base
            expect(palette.members.text, on: base, 4.5, name + " text")
            expect(palette.members.muted, on: base, 3, name + " muted")
            expect(palette.members.accent, on: base, 3, name + " accent")
            expect(palette.members.dangerText, on: base, 4.5, name + " danger")
            let tile = palette.members.selectionTile.composited(over: base)
            expect(palette.members.accentText, on: tile, 3, name + " selected")
            for pair in [palette.prominent, palette.newButton, palette.overdueChip, palette.checkboxDone] {
                guard let pair else { continue }
                expect(pair.labelRGBA, on: pair.fillRGBA, 4.5, name + " pair")
            }
        }
        for item in ThemeStyle.RibbonItem.allCases.map(\.rawValue) {
            let active = ActiveTheme(
                theme: try theme(color, item: item, appearance), appearance: appearance, accent: nil, options: [:])
            let page = ThemePalette(active)
            check(page, "page")
            for area in ThemePalette.Area.allCases where area != .page { check(page.scoped(to: area), "\(area)") }
            check(page.onDialog(), "dialog")
            let panel = try #require(page.tabletInspector)
            check(panel, "panel of the iPad")
            let tab = page.resolved[.inspectorTabActiveBG].composited(over: panel.base)
            expect(panel.activeInspectorTab.iconRGBA, on: tab, 3, "active tab of the panel")
            for token in [ColorToken.cardBG, .kanbanLaneBG, .tableHeadBG, .calendarEntryBG] {
                check(try #require(page.ownSurface(token)), token.rawValue)
            }
            let today = page.calendarToday
            expect(today.labelRGBA, on: today.fillRGBA, 4.5, "today")
            let menu = MenuWindowPalettes(active)
            check(menu.window, "menu window")
            check(menu.box, "menu box")
            let bar = page.bottomBar
            check(bar.palette, "bottom bar")
            let tile = resolvedTile(page, .bottomBarActiveBG, drawn: bar.tile != nil)
            expect(bar.activeRGBA, on: tile.composited(over: bar.palette.base), 3, "bottom bar \(item)")
            let rail = page.tabletRail(columnShown: true)
            let mark = resolvedTile(page, .tabletRailActiveBG, drawn: rail.tile != nil)
            expect(rail.activeRGBA, on: mark.composited(over: rail.palette.base), 3, "rail \(item)")
        }
    }

    private func resolvedTile(_ palette: ThemePalette, _ token: ColorToken, drawn: Bool) -> RGBA {
        drawn ? palette.resolved[token] : RGBA(red: 0, green: 0, blue: 0, alpha: 0)
    }
}

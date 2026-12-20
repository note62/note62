import CoreGraphics
import Testing

@testable import SharedUI

/// The default height of the Settings window is computed from the list of sections (#910), not a fixed number.
@Suite("Okno Nastavení: výchozí výška")
struct SettingsWindowHeightTests {
    private static var realGroups: [Int] { SettingsSection.Group.allCases.map { $0.sections.count } }

    @Test("výška seznamu se skládá z okrajů, nadpisů skupin a řádků")
    func listHeightFromParts() {
        // One group of two rows: top inset + title + 2 rows + 2 gaps + bottom inset.
        let expected: CGFloat = 16 + 16 + 2 * 28 + 2 * 2 + 10
        #expect(SettingsWindowLayout.listHeight(groupSizes: [2]) == expected)
        // A second group adds its parts and the gap between groups.
        #expect(SettingsWindowLayout.listHeight(groupSizes: [2, 1]) == expected + 16 + 28 + 2 + 16)
    }

    @Test("přidání položky výšku zvětší, přidání skupiny také")
    func addingGrows() {
        let base = Self.realGroups
        var more = base
        more[0] += 1
        #expect(
            SettingsWindowLayout.defaultHeight(groupSizes: more, minHeight: 100, visibleScreenHeight: nil)
                > SettingsWindowLayout.defaultHeight(groupSizes: base, minHeight: 100, visibleScreenHeight: nil))
        #expect(
            SettingsWindowLayout.defaultHeight(groupSizes: base + [1], minHeight: 100, visibleScreenHeight: nil)
                > SettingsWindowLayout.defaultHeight(groupSizes: base, minHeight: 100, visibleScreenHeight: nil))
    }

    @Test("skutečné menu se vejde do výchozí výšky na velké obrazovce")
    func realListFits() {
        let need = SettingsWindowLayout.listHeight(groupSizes: Self.realGroups)
        let height = SettingsWindowLayout.defaultHeight(
            groupSizes: Self.realGroups, minHeight: 480, visibleScreenHeight: 1400)
        #expect(height == max(need, 480))
        #expect(height >= need)
    }

    @Test("strop podle viditelné plochy obrazovky, menu se pak posouvá")
    func cappedByScreen() {
        let height = SettingsWindowLayout.defaultHeight(
            groupSizes: Self.realGroups, minHeight: 480, visibleScreenHeight: 520)
        #expect(height == 520 - SettingsWindowLayout.titleBarAllowance)
        // Never below the minimum, even on a tiny screen.
        #expect(
            SettingsWindowLayout.defaultHeight(groupSizes: Self.realGroups, minHeight: 480, visibleScreenHeight: 300)
                == 480)
    }

    @Test("uložená menší výška se zvětší na výchozí, větší zůstane")
    func savedHeight() {
        #expect(SettingsWindowLayout.openingHeight(saved: 500, default: 640) == 640)
        #expect(SettingsWindowLayout.openingHeight(saved: 900, default: 640) == 900)
        #expect(SettingsWindowLayout.openingHeight(saved: 640, default: 640) == 640)
    }
}

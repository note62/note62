import Testing
import ThemeKit

@testable import SharedUI

@Suite struct DockIconVariantTests {
    @Test func systemModeFollowsTheSystem() {
        #expect(DockIconVariant.variant(mode: .system, system: .light) == .light)
        #expect(DockIconVariant.variant(mode: .system, system: .dark) == .dark)
    }

    @Test func forcedModeWinsOverTheSystem() {
        #expect(DockIconVariant.variant(mode: .dark, system: .light) == .dark)
        #expect(DockIconVariant.variant(mode: .light, system: .dark) == .light)
        #expect(DockIconVariant.variant(mode: .dark, system: .dark) == .dark)
        #expect(DockIconVariant.variant(mode: .light, system: .light) == .light)
    }

    @Test func everyModeAndSystemAppearanceGivesAVariantWithItsOwnImage() {
        var names = Set<String>()
        for mode in AppearanceMode.allCases {
            for system in [Appearance.light, .dark] {
                names.insert(DockIconVariant.variant(mode: mode, system: system).imageName)
            }
        }
        #expect(names == ["DockIconLight", "DockIconDark"])
    }
}

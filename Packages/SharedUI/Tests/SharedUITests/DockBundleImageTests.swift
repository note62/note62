import Testing
import ThemeKit

@testable import SharedUI

@Suite struct DockBundleImageTests {
    @Test func theDefaultStyleKeepsTheIconOfTheBundle() {
        for mode in AppearanceMode.allCases {
            #expect(DockIconStyle().bundleImageName(mode: mode, system: .light) == nil)
            #expect(DockIconStyle().bundleImageName(mode: mode, system: .dark) == nil)
        }
    }

    @Test func aChosenStyleFollowsTheModeAndTheSystem() {
        let heart = DockIconStyle(color: .followMode, motif: .heart)
        #expect(heart.bundleImageName(mode: .system, system: .dark) == "DockIconHeartDark")
        #expect(heart.bundleImageName(mode: .system, system: .light) == "DockIconHeartLight")
        #expect(heart.bundleImageName(mode: .light, system: .dark) == "DockIconHeartLight")
        #expect(heart.bundleImageName(mode: .dark, system: .light) == "DockIconHeartDark")
        let violet = DockIconStyle(color: .violet, motif: .digits)
        #expect(violet.bundleImageName(mode: .dark, system: .light) == "DockIconViolet62")
    }
}

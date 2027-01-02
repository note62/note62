import Testing
import ThemeKit

@testable import SharedUI

@Suite struct DockTileChoiceTests {
    private static var allStyles: [DockIconStyle] {
        DockIconColor.allCases.flatMap { color in IconMotif.allCases.map { DockIconStyle(color: color, motif: $0) } }
            + PlayfulIcon.allCases.map { DockIconStyle(playful: $0) }
    }

    @Test func storedValuesReadBackAsTheSameChoice() {
        for style in Self.allStyles {
            for mode in AppearanceMode.allCases {
                let choice = DockTileChoice(style: style, appearanceMode: mode)
                let stored = choice.storedValues
                #expect(DockTileChoice(read: { stored[$0] }) == choice)
            }
        }
    }

    @Test func missingValuesGiveTheDefault() {
        let choice = DockTileChoice(read: { _ in nil })
        #expect(choice == DockTileChoice())
        #expect(choice.imageName(systemIsDark: false) == nil)
        #expect(choice.imageName(systemIsDark: true) == nil)
    }

    @Test func unknownOrForeignValuesGiveTheDefault() {
        let stored: [String: Any] = [
            DockTileChoice.colorKey: "../../../etc/passwd",
            DockTileChoice.motifKey: 42,
            DockTileChoice.modeKey: "Dark",
        ]
        #expect(DockTileChoice(read: { stored[$0] }) == DockTileChoice())
    }

    /// A playful icon (#1715) is stored in place of the color, which an older version does not know and reads as the
    /// default, so its name may never be a color.
    @Test func playfulIconsAreStoredInPlaceOfTheColor() {
        let choice = DockTileChoice(style: DockIconStyle(playful: .whale), mode: .dark)
        #expect(
            choice.storedValues == [
                DockTileChoice.colorKey: "whale", DockTileChoice.motifKey: "circle", DockTileChoice.modeKey: "dark",
            ])
        #expect(choice.imageName(systemIsDark: false) == "DockIconWhale")
        for icon in PlayfulIcon.allCases {
            let stored = DockTileChoice(style: DockIconStyle(playful: icon)).storedValues
            #expect(stored[DockTileChoice.colorKey] == icon.rawValue && stored[DockTileChoice.motifKey] == "circle")
            #expect(DockIconColor(rawValue: icon.rawValue) == nil)
        }
    }

    @Test func oneUnknownValueKeepsTheOthers() {
        let stored: [String: Any] = [
            DockTileChoice.colorKey: "rose",
            DockTileChoice.motifKey: "star",
            DockTileChoice.modeKey: "dark",
        ]
        let choice = DockTileChoice(read: { stored[$0] })
        #expect(choice == DockTileChoice(style: DockIconStyle(color: .rose, motif: .circle), mode: .dark))
    }

    @Test func defaultStyleKeepsTheIconOfTheBundleInEveryMode() {
        for mode in AppearanceMode.allCases {
            let choice = DockTileChoice(style: DockIconStyle(), appearanceMode: mode)
            #expect(choice.imageName(systemIsDark: false) == nil)
            #expect(choice.imageName(systemIsDark: true) == nil)
        }
    }

    /// After quitting, the tile shows the same image the running app showed (`DockIconController`).
    @Test func tileMatchesTheIconOfTheRunningApp() {
        for style in Self.allStyles where style != DockIconStyle() {
            for mode in AppearanceMode.allCases {
                for system in [Appearance.light, .dark] {
                    let running = style.imageName(for: DockIconVariant.variant(mode: mode, system: system))
                    let tile = DockTileChoice(style: style, appearanceMode: mode)
                        .imageName(systemIsDark: system == .dark)
                    #expect(tile == running)
                    #expect(DockIconStyle.allImageNames.contains(running))
                }
            }
        }
    }

    @Test func followModeColorFollowsTheModeAndTheSystem() {
        let heart = DockIconStyle(color: .followMode, motif: .heart)
        #expect(DockTileChoice(style: heart, mode: .system).imageName(systemIsDark: true) == "DockIconHeartDark")
        #expect(DockTileChoice(style: heart, mode: .system).imageName(systemIsDark: false) == "DockIconHeartLight")
        #expect(DockTileChoice(style: heart, mode: .light).imageName(systemIsDark: true) == "DockIconHeartLight")
        #expect(DockTileChoice(style: heart, mode: .dark).imageName(systemIsDark: false) == "DockIconHeartDark")
        let violet = DockIconStyle(color: .violet, motif: .digits)
        #expect(DockTileChoice(style: violet, mode: .dark).imageName(systemIsDark: false) == "DockIconViolet62")
    }
}

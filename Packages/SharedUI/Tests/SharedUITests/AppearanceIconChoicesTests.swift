import Testing
import ThemeKit

@testable import SharedUI

/// The choice of the Dock and the menu bar icon on the Appearance page (#928).
@MainActor
@Suite struct AppearanceIconChoicesTests {
    @Test func theDockGridHasEveryStyleOnceWithTheDefaultFirst() {
        let grid = DockIconStyle.gridOrder
        #expect(grid.count == DockIconColor.allCases.count * IconMotif.allCases.count)
        #expect(Set(grid).count == grid.count)
        #expect(grid.first == DockIconStyle())
    }

    @Test func thePlayfulIconsAreAGroupOfTheirOwn() {
        #expect(
            DockIconStyle.playfulOrder.map(\.playful) == [
                .whale, .octopus, .crow, .ermine, .firefly, .pushpin, .paperclip, .fox, .owl, .snail, .chameleon,
                .panda, .penguin, .bee,
            ])
        #expect(DockIconStyle.gridOrder.allSatisfy { $0.playful == nil })
        let model = AppearanceModel(store: MemoryAppearanceStore())
        model.setDockIcon(DockIconStyle(playful: .crow))
        let all = DockIconStyle.gridOrder + DockIconStyle.playfulOrder
        #expect(all.filter { model.isSelected(dockIcon: $0) } == [DockIconStyle(playful: .crow)])
    }

    @Test func theDockGridListsCirclesThenHeartsThenNumbers() {
        let grid = DockIconStyle.gridOrder
        let colors = DockIconColor.allCases.count
        for (index, style) in grid.enumerated() {
            #expect(style.motif == IconMotif.allCases[index / colors])
            #expect(style.color == DockIconColor.allCases[index % colors])
        }
        #expect(grid.prefix(colors).allSatisfy { $0.motif == .circle })
        #expect(grid.suffix(colors).allSatisfy { $0.motif == .digits })
    }

    @Test func theMenuBarGridListsCirclesThenHeartsThenNumbers() {
        let grid = MenuBarIconStyle.gridOrder
        #expect(Set(grid) == Set(MenuBarIconStyle.allCases))
        #expect(grid.count == MenuBarIconStyle.allCases.count)
        #expect(grid.map(\.motif) == [.circle, .circle, .heart, .heart, .digits, .digits])
        #expect(grid.first == .squareCircle)
    }

    @Test func thePreviewOfTheIconOfTheAppFollowsTheMode() {
        let style = DockIconStyle(color: .followMode, motif: .heart)
        #expect(style.previewImageName(mode: .system, system: .light) == "DockIconHeartLight")
        #expect(style.previewImageName(mode: .system, system: .dark) == "DockIconHeartDark")
        #expect(style.previewImageName(mode: .dark, system: .light) == "DockIconHeartDark")
        #expect(style.previewImageName(mode: .light, system: .dark) == "DockIconHeartLight")
    }

    @Test func thePreviewOfAColorIsTheSameInBothModes() {
        let style = DockIconStyle(color: .violet, motif: .digits)
        #expect(style.previewImageName(mode: .system, system: .light) == "DockIconViolet62")
        #expect(style.previewImageName(mode: .dark, system: .light) == "DockIconViolet62")
    }

    @Test func everyPreviewIsAnImageOfTheCatalog() {
        let names = Set(DockIconStyle.allImageNames)
        for style in DockIconStyle.gridOrder + DockIconStyle.playfulOrder {
            for appearance in Appearance.allCases {
                #expect(names.contains(style.previewImageName(mode: .system, system: appearance)))
            }
        }
    }

    @Test func aCardSelectsTheDockIcon() {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        #expect(model.isSelected(dockIcon: DockIconStyle()))
        let rose = DockIconStyle(color: .rose, motif: .heart)
        model.setDockIcon(rose)
        #expect(model.isSelected(dockIcon: rose))
        #expect(!model.isSelected(dockIcon: DockIconStyle()))
        #expect(DockIconStyle.gridOrder.filter { model.isSelected(dockIcon: $0) } == [rose])
    }

    @Test func aCardSelectsTheMenuBarIcon() {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        #expect(model.isSelected(menuBarIcon: .squareCircle))
        model.setMenuBarIcon(.digits)
        #expect(MenuBarIconStyle.allCases.filter { model.isSelected(menuBarIcon: $0) } == [.digits])
    }

    @Test func resetAppearanceBringsBackTheDefaultIcons() {
        let model = AppearanceModel(store: MemoryAppearanceStore())
        model.setDockIcon(DockIconStyle(color: .amber, motif: .digits))
        model.setMenuBarIcon(.heart)
        model.resetAll()
        #expect(model.isSelected(dockIcon: DockIconStyle()))
        #expect(model.isSelected(menuBarIcon: .squareCircle))
    }
}

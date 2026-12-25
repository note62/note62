import Foundation
import Testing
import ThemeKit

@testable import SharedUI

@MainActor
private final class FakeIconSystem: AppIconSystem {
    var supportsAlternateIcons = true
    var alternateIconName: String?
    var refuses = false
    private(set) var requests: [String?] = []

    init(alternateIconName: String? = nil) {
        self.alternateIconName = alternateIconName
    }

    func setAlternateIconName(_ alternateIconName: String?) async throws {
        requests.append(alternateIconName)
        if refuses { throw CocoaError(.featureUnsupported) }
        self.alternateIconName = alternateIconName
    }
}

@MainActor
struct AppIconChoiceTests {
    private let rose = DockIconStyle(color: .rose, motif: .heart)

    @Test func namesLeadBackToTheirStyle() {
        for style in DockIconStyle.gridOrder {
            #expect(DockIconStyle(alternateIconName: style.alternateIconName) == style)
        }
        #expect(Set(DockIconStyle.gridOrder.map(\.appIconSetName)).count == DockIconStyle.gridOrder.count)
        #expect(DockIconStyle().alternateIconName == nil)
        #expect(DockIconStyle().appIconSetName == "AppIcon")
        #expect(rose.alternateIconName == "AppIconRoseHeart")
        #expect(DockIconStyle(color: .followMode, motif: .digits).alternateIconName == "AppIcon62")
    }

    @Test func anUnknownNameIsTheDefaultIcon() {
        #expect(DockIconStyle(alternateIconName: "AppIconGone") == DockIconStyle())
    }

    @Test func everyStyleHasItsIconSetAndItsPreview() throws {
        let root = URL(filePath: #filePath).appending(path: "../../../../../Apps/Note62-iOS/Assets.xcassets")
            .standardizedFileURL
        for style in DockIconStyle.gridOrder {
            for folder in [style.appIconSetName + ".appiconset", style.iconPreviewName + ".imageset"] {
                let set = root.appending(path: folder)
                let data = try Data(contentsOf: set.appending(path: "Contents.json"))
                let contents = try JSONDecoder().decode(Contents.self, from: data)
                #expect(!contents.images.isEmpty, "\(folder)")
                for image in contents.images {
                    let file = set.appending(path: image.filename).path
                    #expect(FileManager.default.fileExists(atPath: file), "\(folder)")
                }
                // Only the color that follows the mode has more than one look.
                #expect((contents.images.count > 1) == (style.color == .followMode), "\(folder)")
            }
        }
    }

    private struct Contents: Decodable {
        struct Image: Decodable { let filename: String }
        let images: [Image]
    }

    @Test func theSelectionIsReadFromTheSystem() {
        let system = FakeIconSystem(alternateIconName: "AppIconRoseHeart")
        let model = AppIconModel(system: system)
        #expect(model.selected == rose)
        system.alternateIconName = nil
        model.refresh()
        #expect(model.selected == DockIconStyle())
    }

    @Test func aChoiceChangesTheIcon() async {
        let system = FakeIconSystem()
        let model = AppIconModel(system: system)
        await model.choose(rose)
        #expect(model.selected == rose)
        #expect(!model.changeFailed)
        await model.choose(DockIconStyle())
        #expect(model.selected == DockIconStyle())
        #expect(system.requests == ["AppIconRoseHeart", nil])
    }

    @Test func thePresentIconIsNotSetAgain() async {
        let system = FakeIconSystem()
        await AppIconModel(system: system).choose(DockIconStyle())
        #expect(system.requests.isEmpty)
    }

    @Test func aRefusedChangeKeepsTheSelectionAndSaysSo() async {
        let system = FakeIconSystem(alternateIconName: "AppIconRoseHeart")
        system.refuses = true
        let model = AppIconModel(system: system)
        await model.choose(DockIconStyle(color: .amber, motif: .circle))
        #expect(model.selected == rose)
        #expect(model.changeFailed)
    }
}

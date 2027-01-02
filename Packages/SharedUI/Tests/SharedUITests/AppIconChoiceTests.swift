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
    private static let all = DockIconStyle.gridOrder + DockIconStyle.playfulOrder
    private let rose = DockIconStyle(color: .rose, motif: .heart)

    @Test func namesLeadBackToTheirStyle() {
        for style in Self.all {
            #expect(DockIconStyle(alternateIconName: style.alternateIconName) == style)
        }
        #expect(Set(Self.all.map(\.appIconSetName)).count == Self.all.count)
        #expect(
            DockIconStyle.playfulOrder.map(\.alternateIconName) == [
                "AppIconWhale", "AppIconOctopus", "AppIconCrow", "AppIconErmine", "AppIconFirefly", "AppIconPushpin",
                "AppIconPaperclip", "AppIconFox", "AppIconOwl", "AppIconSnail", "AppIconChameleon", "AppIconPanda",
                "AppIconPenguin", "AppIconBee",
            ])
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
        for style in Self.all {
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
                #expect(contents.images.contains { $0.appearances != nil } == style.followsAppearance, "\(folder)")
            }
        }
    }

    /// A playful icon (#1715) on iOS is a full square without alpha, which the system masks, in the sizes of the system
    /// only (an image of 1024 px would take 2 MB in the app). No picture carries metadata.
    @Test func playfulPicturesAreOpaqueAndWithoutMetadata() throws {
        let apps = URL(filePath: #filePath).appending(path: "../../../../../Apps").standardizedFileURL
        let phone = apps.appending(path: "Note62-iOS/Assets.xcassets")
        for style in DockIconStyle.playfulOrder {
            let set = phone.appending(path: "\(style.appIconSetName).appiconset")
            let contents = try JSONDecoder().decode(
                Contents.self, from: try Data(contentsOf: set.appending(path: "Contents.json")))
            let sizes = contents.images.map { "\($0.size ?? "") \($0.scale ?? "")" }
            #expect(Set(sizes).isSuperset(of: ["60x60 2x", "60x60 3x", "76x76 2x", "83.5x83.5 2x"]), "\(style)")
            var pictures: [PNG] = []
            for image in contents.images {
                let icon = try PNG(set.appending(path: image.filename))
                let points = try #require(Double(image.size?.split(separator: "x").first ?? ""))
                let scale = try #require(Double(image.scale?.dropLast() ?? ""))
                #expect(Double(icon.width) == points * scale && icon.height == icon.width, "\(image.filename)")
                #expect(icon.colorType == 2, "\(style) \(image.filename)")
                pictures.append(icon)
            }
            let preview = try PNG(phone.appending(path: "\(style.iconPreviewName).imageset/preview.png"))
            #expect(preview.width == 180 && preview.height == 180 && preview.colorType == 2, "\(style)")
            let name = style.imageName(for: .light)
            let folder = apps.appending(path: "Note62-macOS/Assets.xcassets/\(name).imageset")
            let file = try #require(
                try FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix(".png") })
            let source = try PNG(
                apps.appending(path: "../Brand/playful-icons/\(style.playful?.rawValue ?? "").png").standardizedFileURL)
            #expect(source.width == 1024 && source.height == 1024 && source.colorType == 2, "\(style)")
            for png in pictures + [source, preview, try PNG(folder.appending(path: file))] {
                #expect(png.chunks.subtracting(["IHDR", "sRGB", "iCCP", "gAMA", "cHRM", "IDAT", "IEND"]).isEmpty)
            }
        }
    }

    /// The header and the names of the chunks of a PNG file.
    private struct PNG {
        var width = 0
        var height = 0
        /// 2 is RGB, 6 is RGB with alpha.
        var colorType = 0
        var chunks: Set<String> = []

        init(_ url: URL) throws {
            let bytes = [UInt8](try Data(contentsOf: url))
            func number(_ at: Int) -> Int { bytes[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
            (width, height, colorType) = (number(16), number(20), Int(bytes[25]))
            var position = 8
            while position + 8 <= bytes.count {
                chunks.insert(String(bytes[position + 4..<position + 8].map { Character(UnicodeScalar($0)) }))
                position += 12 + number(position)
            }
        }
    }

    private struct Contents: Decodable {
        struct Appearance: Decodable { let value: String }
        struct Image: Decodable {
            let filename: String
            let size: String?
            let scale: String?
            let appearances: [Appearance]?
        }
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

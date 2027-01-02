import CoreGraphics
import Foundation
import Testing

@testable import SharedUI

/// The choice of the Dock icon and of the menu bar mark (#927).
@MainActor
@Suite struct IconStyleTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    @Test func defaultsAreTheIconOfTheApp() {
        let settings = AppearanceSettings()
        #expect(settings.dockIcon == DockIconStyle(color: .followMode, motif: .circle))
        #expect(settings.menuBarIcon == .squareCircle)
        #expect(settings.dockIcon.imageName(for: .light) == "DockIconLight")
        #expect(settings.dockIcon.imageName(for: .dark) == "DockIconDark")
    }

    @Test func theChoiceIsSavedAndRestored() throws {
        let scratch = TestDefaults("icon-style")
        defer { scratch.cleanup() }
        let store = UserDefaultsAppearanceStore(defaults: scratch.defaults)
        let first = AppearanceModel(store: store)
        first.setDockIcon(DockIconStyle(color: .violet, motif: .digits))
        first.setMenuBarIcon(.heart)
        let second = AppearanceModel(store: store)
        #expect(second.settings.dockIcon == DockIconStyle(color: .violet, motif: .digits))
        #expect(second.settings.menuBarIcon == .heart)
    }

    @Test func settingsOfAnOlderVersionGetTheDefaults() throws {
        let old = #"{"mode": "dark", "boldFolders": false}"#
        let settings = try JSONDecoder().decode(AppearanceSettings.self, from: Data(old.utf8))
        #expect(settings.mode == .dark)
        #expect(settings.dockIcon == DockIconStyle())
        #expect(settings.menuBarIcon == .squareCircle)
    }

    @Test func unknownStoredValuesFallBackToTheDefaults() throws {
        let stored = #"{"mode": "dark", "dockIcon": {"color": "teal", "motif": "star"}, "menuBarIcon": "clover"}"#
        let settings = try JSONDecoder().decode(AppearanceSettings.self, from: Data(stored.utf8))
        #expect(settings.mode == .dark)
        #expect(settings.dockIcon == DockIconStyle())
        #expect(settings.menuBarIcon == .squareCircle)
        let half = #"{"dockIcon": {"color": "rose", "motif": "star"}}"#
        let partly = try JSONDecoder().decode(AppearanceSettings.self, from: Data(half.utf8))
        #expect(partly.dockIcon == DockIconStyle(color: .rose, motif: .circle))
    }

    @Test func styleMapsToTheNameOfItsImage() {
        #expect(DockIconStyle(color: .followMode, motif: .heart).imageName(for: .light) == "DockIconHeartLight")
        #expect(DockIconStyle(color: .followMode, motif: .digits).imageName(for: .dark) == "DockIcon62Dark")
        #expect(DockIconStyle(color: .rose, motif: .circle).imageName(for: .dark) == "DockIconRose")
        #expect(DockIconStyle(color: .graphite, motif: .heart).imageName(for: .light) == "DockIconGraphiteHeart")
        #expect(DockIconStyle(color: .midnight, motif: .digits).imageName(for: .light) == "DockIconMidnight62")
        // Only the color that follows the mode has a light and a dark image.
        #expect(DockIconStyle(color: .emerald, motif: .heart).followsAppearance == false)
        #expect(DockIconStyle(color: .followMode, motif: .heart).followsAppearance)
    }

    /// The playful icons (#1715) are pictures of their own, the same in both appearances.
    @Test func playfulIconsHaveOneImage() {
        #expect(
            DockIconStyle.playfulOrder.map { $0.imageName(for: .light) } == [
                "DockIconWhale", "DockIconOctopus", "DockIconCrow", "DockIconErmine", "DockIconFirefly",
                "DockIconPushpin", "DockIconPaperclip", "DockIconFox", "DockIconOwl", "DockIconSnail",
                "DockIconChameleon", "DockIconPanda", "DockIconPenguin", "DockIconBee",
            ])
        for style in DockIconStyle.playfulOrder {
            #expect(style.imageName(for: .dark) == style.imageName(for: .light))
            #expect(!style.followsAppearance)
            #expect(style != DockIconStyle())
        }
    }

    @Test func thePlayfulChoiceIsSavedAndRestored() throws {
        for style in DockIconStyle.playfulOrder {
            let data = try JSONEncoder().encode(style)
            #expect(try JSONDecoder().decode(DockIconStyle.self, from: data) == style)
            // What an older version reads: the color and the motif of the default icon.
            let stored = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
            #expect(stored["color"] == "followMode" && stored["motif"] == "circle")
        }
    }

    /// The colors and motifs are stored as before the playful icons.
    @Test func aColorIsStoredWithoutThePlayfulIcon() throws {
        let data = try JSONEncoder().encode(DockIconStyle(color: .rose, motif: .heart))
        let stored = try #require(try JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(stored == ["color": "rose", "motif": "heart"])
        #expect(
            try JSONDecoder().decode(DockIconStyle.self, from: data) == DockIconStyle(color: .rose, motif: .heart))
    }

    @Test func aPlayfulIconHasNoColorAndAnUnknownOneIsSkipped() throws {
        let mixed = #"{"color": "rose", "motif": "heart", "playful": "crow"}"#
        #expect(
            try JSONDecoder().decode(DockIconStyle.self, from: Data(mixed.utf8)) == DockIconStyle(playful: .crow))
        let unknown = #"{"color": "followMode", "motif": "circle", "playful": "unicorn"}"#
        #expect(try JSONDecoder().decode(DockIconStyle.self, from: Data(unknown.utf8)) == DockIconStyle())
    }

    /// 7 colors x 3 motifs, the color that follows the mode in both appearances, and 14 playful icons: 38 images, all
    /// in the catalog.
    @Test func everyImageIsInTheAssetCatalog() {
        let names = DockIconStyle.allImageNames
        #expect(names.count == 38)
        let catalog = Self.root.appendingPathComponent("Apps/Note62-macOS/Assets.xcassets")
        for name in names {
            let folder = catalog.appendingPathComponent("\(name).imageset")
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            #expect(files.contains { $0.hasSuffix(".png") }, "no image for \(name)")
        }
    }

    @Test func menuBarStylesHaveTheirMotifs() {
        #expect(MenuBarIconStyle.allCases.count == 6)
        let inSquare: [MenuBarIconStyle] = MenuBarIconStyle.allCases.filter(\.inSquare)
        #expect(inSquare == [.squareCircle, .squareHeart, .squareDigits])
        #expect(MenuBarIconStyle.squareDigits.motif == .digits)
        #expect(MenuBarIconStyle.heart.motif == .heart)
    }

    /// The digits are the outlines of the wordmark, not a font: the same path data as in the logo.
    @Test func digitsAreTheOutlinesOfTheLogo() throws {
        let logo = try String(contentsOf: Self.root.appendingPathComponent("Brand/note62-logo.svg"), encoding: .utf8)
        #expect(logo.contains(#"<path transform="translate(236 0)" d="\#(IconMotifPath.six)"/>"#))
        #expect(logo.contains(#"<path transform="translate(306 0)" d="\#(IconMotifPath.two)"/>"#))
    }

    @Test func pathsParseToTheirBounds() {
        let six = IconMotifPath.parse(IconMotifPath.six).boundingBoxOfPath
        #expect(abs(six.minX) < 0.01 && abs(six.maxX - 66) < 0.01)
        #expect(abs(six.minY + 2) < 0.01 && abs(six.maxY - 102) < 0.01)
        let two = IconMotifPath.parse(IconMotifPath.two).boundingBoxOfPath
        #expect(abs(two.maxX - 66) < 0.01 && abs(two.maxY - 100) < 0.01)
    }

    @Test func menuBarMarksFitTheirBox() {
        for style in MenuBarIconStyle.allCases {
            let box = IconMotifPath.menuBarPath(style, side: 18).boundingBoxOfPath
            #expect(box.minX >= -0.01 && box.minY >= -0.5 && box.maxX <= 18.01 && box.maxY <= 18.5, "\(style): \(box)")
            #expect(box.width > 12, "\(style) is too small: \(box)")
        }
        // The motif alone is centered and fills the width.
        let digits = IconMotifPath.menuBarPath(.digits, side: 18).boundingBoxOfPath
        #expect(abs(digits.midX - 9) < 0.01 && abs(digits.width - 18) < 0.01)
    }

    /// The square of the marks is the whole box, with whole coordinates so that its edges are sharp (#1315).
    @Test func squareMarksFillTheWholeBox() {
        for style in MenuBarIconStyle.allCases where style.inSquare {
            let box = IconMotifPath.menuBarPath(style, side: 18).boundingBoxOfPath
            #expect(
                box.minX == 0 && box.minY == 0 && abs(box.width - 18) < 0.001 && abs(box.height - 18) < 0.001,
                "\(style): \(box)")
        }
    }

    /// The hole of the square is a hole: the even-odd rule leaves the centre of the circle empty, the corner of the
    /// square stays filled.
    @Test func squareMarksHaveTheMotifCutOut() {
        let path = IconMotifPath.menuBarPath(.squareCircle, side: 18)
        #expect(!path.contains(CGPoint(x: 9, y: 9), using: .evenOdd))
        #expect(path.contains(CGPoint(x: 4, y: 9), using: .evenOdd))
        let heart = IconMotifPath.menuBarPath(.heart, side: 18)
        #expect(heart.contains(CGPoint(x: 9, y: 9), using: .evenOdd))
    }
}

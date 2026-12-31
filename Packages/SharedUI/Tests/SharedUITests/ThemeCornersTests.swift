import Foundation
import SwiftUI
import Testing

@testable import SharedUI
@testable import ThemeKit

/// The radii of the theme in the palette of every part of the window (`style.corners`, docs/14).
@Suite("The corners of the theme")
struct ThemeCornersTests {
    /// The palette of the window and of each of its parts.
    private func palettes(_ theme: Theme, _ appearance: Appearance = .light) -> [ThemePalette] {
        let window = ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:]))
        return [window] + ThemePalette.Area.allCases.map { window.scoped(to: $0) }
    }

    private func theme(_ corners: ThemeStyle.Corners, chips: String = "rounded") throws -> Theme {
        let json = """
            {"schemaVersion": 2, "id": "test", "name": "Test", "version": "1.0.0", "appearances": ["light"],
             "tokens": {"light": {}}, "style": {"corners": "\(corners.rawValue)", "chips": "\(chips)"}}
            """
        return try ThemeParser.parse(Data(json.utf8), base: .note62, latest: Theme.builtInSchemaVersion)
    }

    /// What a shape draws, its kind of corners included.
    private func outline(_ shape: RoundedRectangle) -> Path {
        shape.path(in: CGRect(x: 0, y: 0, width: 80, height: 60))
    }

    @Test(arguments: Theme.builtIn.map(\.id), Appearance.allCases)
    func theBuiltInThemesKeepTheirRadii(id: String, appearance: Appearance) throws {
        for palette in palettes(try #require(Theme.builtIn.first { $0.id == id }), appearance) {
            for radius: CGFloat in [3, 4, 5, 6, 7, 8, 10, 12, 14, 16] {
                #expect(palette.radius(radius) == radius)
                #expect(outline(palette.rect(radius)) == outline(RoundedRectangle(cornerRadius: radius)))
                #expect(outline(palette.chipRect(radius)) == outline(RoundedRectangle(cornerRadius: radius)))
            }
            #expect(palette.overdueBadge.radius == 5)
            #expect(AppButtonColors(palette).corners == .standard)
        }
    }

    @Test func everyPartOfTheWindowHasTheSameScale() throws {
        for (corners, expected) in [(ThemeStyle.Corners.square, CGFloat(0)), (.small, 5), (.round, 16)] {
            for palette in palettes(try theme(corners)) {
                #expect(palette.radius(10) == expected)
                #expect(outline(palette.rect(10)) == outline(RoundedRectangle(cornerRadius: expected)))
                #expect(palette.chipRadius(10) == expected)
                #expect(AppButtonColors(palette).corners == corners)
            }
        }
    }

    @Test func aCheckBoxAndACapsuleStayAsTheyAre() throws {
        #expect(outline(RoundedRectangle.checkBox(5)) == outline(RoundedRectangle(cornerRadius: 5)))
        for palette in palettes(try theme(.square, chips: "capsule")) {
            #expect(palette.chipRadius(4) >= 50)
        }
    }
}

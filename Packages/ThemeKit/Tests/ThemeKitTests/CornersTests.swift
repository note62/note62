import Foundation
import SwiftUI
import Testing

@testable import ThemeKit

// The scale of the radii (`style.corners`, docs/14).

private typealias Corners = ThemeStyle.Corners

private func theme(corners: String) throws -> Theme {
    try ThemeParser.parse(
        themeJSON(extra: ##""schemaVersion": 2, "style": {"corners": "\##(corners)"}"##), base: Theme.note62,
        latest: Theme.builtInSchemaVersion)
}

/// What a shape draws, its kind of corners included.
private func outline(_ shape: RoundedRectangle) -> Path { shape.path(in: CGRect(x: 0, y: 0, width: 80, height: 60)) }

/// Every radius the app and the preview had before the scale, and the zero of a panel without a frame.
private let radiiOfToday: [CGFloat] = [0, 3, 4, 5, 6, 7, 8, 10, 12, 14, 16]

@Test func theBuiltInThemesKeepEveryRadius() throws {
    for theme in Theme.builtIn {
        for appearance in Appearance.allCases {
            let corners = try #require(theme.resolved(appearance)).style.corners
            for radius in radiiOfToday {
                #expect(corners.radius(radius) == radius, "\(theme.id) \(radius)")
                let today = outline(RoundedRectangle(cornerRadius: radius))
                #expect(outline(corners.rect(radius)) == today, "\(theme.id) \(radius)")
            }
        }
    }
}

@Test func theScaleOfTheCorners() {
    #expect(Corners.allCases.map(\.scale) == [0, 0.5, 1, 1.6])
    #expect(Corners.square.radius(8) == 0)
    #expect(Corners.small.radius(8) == 4)
    #expect(Corners.round.radius(10) == 16)
    #expect(outline(Corners.round.rect(10)) == outline(RoundedRectangle(cornerRadius: 16)))
}

/// A chip of the editor is drawn by hand: 8 pt, but no more than half of its height, as before the scale.
@Test func aRadiusIsAtMostHalfOfTheShorterSide() {
    #expect(Corners.standard.radius(8, in: CGSize(width: 60, height: 14)) == 7)
    #expect(Corners.standard.radius(8, in: CGSize(width: 60, height: 20)) == 8)
    #expect(Corners.round.radius(8, in: CGSize(width: 60, height: 20)) == 10)
    #expect(Corners.round.radius(8, in: CGSize(width: 10, height: 40)) == 5)
    #expect(Corners.square.radius(8, in: CGSize(width: 60, height: 20)) == 0)
}

@Test func theButtonsAndTheCSSHaveTheScaleOfTheTheme() throws {
    let expected = ["square": "0", "small": "0.5", "round": "1.6"]
    for (word, scale) in expected {
        let theme = try theme(corners: word)
        let tokens = try #require(theme.resolved(.light))
        #expect(AppButtonColors(tokens: tokens).corners.rawValue == word)
        let css = try #require(ThemeCSS.render(theme, appearance: .light))
        #expect(css.contains("  --n62-corners: \(scale);\n"), "\(word)")
    }
    // Without a value the style sheet keeps its own factor, which is 1.
    let standard = try #require(ThemeCSS.render(try theme(corners: "standard"), appearance: .light))
    #expect(!standard.contains("--n62-corners"))
}

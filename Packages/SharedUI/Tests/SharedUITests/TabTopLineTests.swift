import SwiftUI
import Testing

@testable import SharedUI

@Suite struct TabTopLineTests {
    private let rect = CGRect(x: 0, y: 0, width: 148, height: 32)

    @Test func thicknessAndOpacityGrowFromNothingToFullAlongTheArc() {
        #expect(TabTopLineShape.thickness(at: 0) == 0)
        #expect(TabTopLineShape.thickness(at: 1) == 4)
        #expect(TabTopLineShape.opacity(at: 0) == 0)
        #expect(TabTopLineShape.opacity(at: 1) == 1)
        let samples = (0...100).map { Double($0) / 100 }
        for (before, after) in zip(samples, samples.dropFirst()) {
            #expect(TabTopLineShape.thickness(at: before) < TabTopLineShape.thickness(at: after))
            #expect(TabTopLineShape.opacity(at: before) <= TabTopLineShape.opacity(at: after))
        }
    }

    /// A line that fades early lets the surface of the tab shine through as a light spot in the corner.
    @Test func theColorStaysFullOverMostOfTheArcAndFadesOnlyNearTheSide() {
        for position in [0.45, 0.5, 0.75] {
            #expect(TabTopLineShape.opacity(at: position) == 1)
        }
        #expect(TabTopLineShape.opacity(at: 0.3) > 0.7)
        #expect(TabTopLineShape.opacity(at: 0.1) < 0.2)
    }

    // `cgPath`: `Path.contains` is off by a few tenths of a point next to a curve.
    @Test func theLineIsFourPointsThickOnTheStraightPartAndEndsWhereTheArcMeetsTheSide() {
        let path = TabTopLineShape(radius: 8).path(in: rect)
        for x: CGFloat in [8.5, 74, 139.5] {
            #expect(path.cgPath.contains(CGPoint(x: x, y: 0.1)))
            #expect(path.cgPath.contains(CGPoint(x: x, y: 3.9)))
            #expect(!path.cgPath.contains(CGPoint(x: x, y: 4.1)))
        }
        // Nothing runs down the sides.
        #expect(path.boundingRect.maxY <= 8.001)
        #expect(path.boundingRect.minX >= -0.001)
        #expect(path.boundingRect.maxX <= 148.001)
    }

    @Test func theOuterEdgeInACornerIsTheArcOfTheTab() {
        let path = TabTopLineShape(radius: 8).path(in: rect)
        // Halfway along the arc: radius 8 around (8, 8), and 4 × sin 45° ≈ 2.83 thick.
        for (distance, inside) in [(8.1, false), (7.9, true), (5.3, true), (5.0, false)] {
            let offset = CGFloat(distance / 2.0.squareRoot())
            #expect(path.cgPath.contains(CGPoint(x: 8 - offset, y: 8 - offset)) == inside)
            #expect(path.cgPath.contains(CGPoint(x: 140 + offset, y: 8 - offset)) == inside)
        }
    }

    /// The corners of the other looks (`corners` of the theme): the line stays 4 pt thick and in the tab.
    @Test(arguments: [4, 12.8] as [CGFloat])
    func theLineFollowsTheCornersOfTheTab(radius: CGFloat) {
        let path = TabTopLineShape(radius: radius).path(in: rect)
        #expect(path.cgPath.contains(CGPoint(x: 74, y: 3.9)) && !path.cgPath.contains(CGPoint(x: 74, y: 4.1)))
        let edge = radius * CGFloat(1 - 0.5.squareRoot())
        #expect(path.cgPath.contains(CGPoint(x: edge + 0.2, y: edge + 0.2)))
        #expect(!path.cgPath.contains(CGPoint(x: edge - 0.2, y: edge - 0.2)))
        #expect(path.boundingRect.maxY <= radius + 0.001)
    }
}

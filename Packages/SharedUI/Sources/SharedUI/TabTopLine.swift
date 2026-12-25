import SwiftUI

/// The accent line on the top edge of the active tab (#1205): full thickness and color along the straight edge; in
/// each round top corner it gets thinner, fades near the side and is gone where the arc meets the side of the tab. Its
/// outer edge is the edge of the tab, only the inner edge moves. Fill the whole tab with it.
public struct TabTopLine: View {
    private let color: Color

    public init(color: Color) {
        self.color = color
    }

    public var body: some View {
        // The corners fade by the angle around their centers. All of the line is within the corner radius of the top.
        let radius = TabTopLineShape.radius
        TabTopLineShape()
            .fill(color)
            .mask(alignment: .top) {
                HStack(spacing: 0) {
                    fade(center: .bottomTrailing, from: 180, leftSide: true)
                        .frame(width: radius)
                    Rectangle()
                    fade(center: .bottomLeading, from: 270, leftSide: false)
                        .frame(width: radius)
                }
                .frame(height: radius)
            }
    }

    /// The opacity over one quarter of a circle, clockwise from `from` degrees.
    private func fade(center: UnitPoint, from: Double, leftSide: Bool) -> AngularGradient {
        let steps = 16
        let stops = (0...steps).map { step in
            let location = Double(step) / Double(steps)
            let opacity = TabTopLineShape.opacity(at: leftSide ? location : 1 - location)
            return Gradient.Stop(color: .black.opacity(opacity), location: location)
        }
        return AngularGradient(
            stops: stops, center: center, startAngle: .degrees(from), endAngle: .degrees(from + 90))
    }
}

/// The filled shape of `TabTopLine`. `position` goes along the arc of a corner, from 0 where it meets the side of the
/// tab to 1 where it meets the top.
struct TabTopLineShape: Shape {
    static let thickness: CGFloat = 4
    static let radius: CGFloat = 8
    /// The part of the arc next to the side where the color fades. With a longer one the surface of the tab shines
    /// through the line as a light spot in the corner (#1236).
    static let fadeEnd = 0.45

    static func thickness(at position: Double) -> CGFloat {
        thickness * CGFloat(sin(position * .pi / 2))
    }

    static func opacity(at position: Double) -> Double {
        let part = min(position / fadeEnd, 1)
        return part * part * (3 - 2 * part)
    }

    func path(in rect: CGRect) -> Path {
        let radius = Self.radius
        let left = CGPoint(x: rect.minX + radius, y: rect.minY + radius)
        let right = CGPoint(x: rect.maxX - radius, y: rect.minY + radius)
        var path = Path()
        // The outer edge: the edge of the tab.
        path.move(to: CGPoint(x: rect.minX, y: left.y))
        path.addArc(
            center: left, radius: radius, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        path.addLine(to: CGPoint(x: right.x, y: rect.minY))
        path.addArc(
            center: right, radius: radius, startAngle: .degrees(270), endAngle: .degrees(360), clockwise: false)
        // The inner edge back: the right corner up, the straight part, the left corner down.
        let steps = 32
        for step in 1...steps {
            let position = Double(step) / Double(steps)
            path.addLine(to: inner(center: right, angle: 2 * .pi - position * .pi / 2, position: position))
        }
        for step in (0...steps).reversed() {
            let position = Double(step) / Double(steps)
            path.addLine(to: inner(center: left, angle: .pi + position * .pi / 2, position: position))
        }
        path.closeSubpath()
        return path
    }

    private func inner(center: CGPoint, angle: Double, position: Double) -> CGPoint {
        let distance = Self.radius - Self.thickness(at: position)
        return CGPoint(x: center.x + distance * CGFloat(cos(angle)), y: center.y + distance * CGFloat(sin(angle)))
    }
}

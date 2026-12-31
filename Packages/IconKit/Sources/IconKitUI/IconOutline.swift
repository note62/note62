import CoreGraphics
import Foundation
import IconKit
import SwiftUI
import Synchronization

/// The bundled SVG of an icon as one filled path with lines of any width. It reads what the Lucide files contain: paths,
/// circles, rectangles, lines and polylines with round caps and joins. A test compares every icon with the image the
/// system draws from the same file.
enum IconOutline {
    private struct Key: Hashable {
        var icon: AppIcon
        var width: Double
    }

    private static let cache = Mutex<[Key: Path]>([:])

    /// The icon on the grid of 24 (y goes down) with lines `width` wide; empty when the file is missing.
    static func path(of icon: AppIcon, width: Double) -> Path {
        let key = Key(icon: icon, width: width)
        if let known = cache.withLock({ $0[key] }) { return known }
        let svg = icon.svgURL.flatMap { try? Data(contentsOf: $0) }
        let path = svg.map { Path(outline(svg: $0, width: width)) } ?? Path()
        cache.withLock { $0[key] = path }
        return path
    }

    /// The icon with `lines` in a square of `side` points.
    static func path(of icon: AppIcon, lines: IconLines, side: CGFloat, flipped: Bool = false) -> Path {
        // Rounded, so that a size that changes smoothly does not fill the cache.
        let width = (lines.width(side: side) * 20).rounded() / 20
        let scale = side / IconLines.grid
        var transform = CGAffineTransform(scaleX: scale, y: scale)
        if flipped { transform = CGAffineTransform(a: scale, b: 0, c: 0, d: -scale, tx: 0, ty: side) }
        return path(of: icon, width: width).applying(transform)
    }

    static func outline(svg: Data, width: Double) -> CGPath {
        let reader = SVGReader()
        let parser = XMLParser(data: svg)
        parser.delegate = reader
        parser.parse()
        let lines = reader.lines.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 4)
        // A union, not one path after the other: a filled shape may turn the other way than its line and cut it out.
        return reader.fills.reduce(lines) { $0.union($1) }
    }
}

/// An icon with thin or bold lines as a shape: sharp at every size.
struct IconShape: Shape {
    let icon: AppIcon
    let lines: IconLines

    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let origin = CGAffineTransform(translationX: rect.midX - side / 2, y: rect.midY - side / 2)
        return IconOutline.path(of: icon, lines: lines, side: side).applying(origin)
    }
}

/// Collects the shapes of an SVG file of Lucide.
private final class SVGReader: NSObject, XMLParserDelegate {
    let lines = CGMutablePath()
    private(set) var fills: [CGPath] = []
    private var fillsAll = false

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
        attributes: [String: String]
    ) {
        func number(_ key: String) -> CGFloat { attributes[key].flatMap(Double.init).map { CGFloat($0) } ?? 0 }
        let shape: CGPath
        switch name {
        case "svg":
            fillsAll = attributes["fill"].map { $0 != "none" } ?? false
            return
        case "path":
            var reader = PathReader(attributes["d"] ?? "")
            shape = reader.read()
        case "circle":
            let radius = number("r")
            shape = CGPath(
                ellipseIn: CGRect(
                    x: number("cx") - radius, y: number("cy") - radius, width: 2 * radius, height: 2 * radius),
                transform: nil)
        case "rect":
            let rect = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
            let rx = attributes["rx"] == nil ? number("ry") : number("rx")
            let ry = attributes["ry"] == nil ? rx : number("ry")
            shape = CGPath(
                roundedRect: rect, cornerWidth: min(rx, rect.width / 2), cornerHeight: min(ry, rect.height / 2),
                transform: nil)
        case "line":
            let line = CGMutablePath()
            line.move(to: CGPoint(x: number("x1"), y: number("y1")))
            line.addLine(to: CGPoint(x: number("x2"), y: number("y2")))
            shape = line
        case "polyline":
            var reader = PathReader("M" + (attributes["points"] ?? ""))
            shape = reader.read()
        default:
            return
        }
        lines.addPath(shape)
        if attributes["fill"].map({ $0 != "none" }) ?? fillsAll { fills.append(shape) }
    }
}

/// Reads the `d` of an SVG path.
private struct PathReader {
    private let text: [UInt8]
    private var index = 0
    private let path = CGMutablePath()
    private var point = CGPoint.zero
    private var start = CGPoint.zero
    /// The second control point of the last curve, for the smooth curves.
    private var control: CGPoint?

    init(_ text: String) { self.text = Array(text.utf8) }

    mutating func read() -> CGPath {
        var command: UInt8 = 0
        while skipSeparators() {
            let byte = text[index]
            if byte >= UInt8(ascii: "A"), byte != UInt8(ascii: "e") {
                command = byte
                index += 1
            } else if command | 0x20 == UInt8(ascii: "z") || command == 0 {
                return path  // A number without a command: the rest cannot be read.
            }
            let before = index
            draw(Character(UnicodeScalar(command | 0x20)), relative: command & 0x20 != 0)
            // Further numbers after a move are lines.
            if command | 0x20 == UInt8(ascii: "m") { command = command & 0x20 | UInt8(ascii: "L") }
            if index == before, command | 0x20 != UInt8(ascii: "z") { return path }
        }
        return path
    }

    private mutating func draw(_ command: Character, relative: Bool) {
        let origin = relative ? point : .zero
        var next: CGPoint?
        switch command {
        case "m":
            point = pair(from: origin)
            start = point
            path.move(to: point)
        case "l":
            line(to: pair(from: origin))
        case "h":
            line(to: CGPoint(x: origin.x + number(), y: point.y))
        case "v":
            line(to: CGPoint(x: point.x, y: origin.y + number()))
        case "c", "s":
            let mirrored = control.map { CGPoint(x: 2 * point.x - $0.x, y: 2 * point.y - $0.y) } ?? point
            let first = command == "c" ? pair(from: origin) : mirrored
            let second = pair(from: origin)
            point = pair(from: origin)
            path.addCurve(to: point, control1: first, control2: second)
            next = second
        case "q":
            let middle = pair(from: origin)
            point = pair(from: origin)
            path.addQuadCurve(to: point, control: middle)
        case "a":
            let radii = CGSize(width: number(), height: number())
            let rotation = number() * .pi / 180
            let isLarge = flag()
            let isClockwise = flag()
            arc(to: pair(from: origin), radii: radii, rotation: rotation, isLarge: isLarge, isClockwise: isClockwise)
        default:
            path.closeSubpath()
            point = start
        }
        control = next
    }

    private mutating func line(to end: CGPoint) {
        point = end
        path.addLine(to: end)
    }

    /// An arc given by its end points (the implementation notes of SVG, B.2.4) as a part of a turned unit circle.
    private mutating func arc(
        to end: CGPoint, radii: CGSize, rotation: CGFloat, isLarge: Bool, isClockwise: Bool
    ) {
        guard radii.width > 0, radii.height > 0, end != point else { return line(to: end) }
        let turn = CGAffineTransform(rotationAngle: rotation)
        let half = CGPoint(x: (point.x - end.x) / 2, y: (point.y - end.y) / 2).applying(turn.inverted())
        let distance = hypot(half.x / radii.width, half.y / radii.height)
        // Radii too small for the distance grow until they reach.
        let rx = radii.width * max(1, distance)
        let ry = radii.height * max(1, distance)
        let unit = CGPoint(x: half.x / rx, y: half.y / ry)
        let square = unit.x * unit.x + unit.y * unit.y
        let offset = (isLarge == isClockwise ? -1 : 1) * max(0, 1 / square - 1).squareRoot()
        let center = CGPoint(x: offset * unit.y, y: -offset * unit.x)
        let middle = CGPoint(x: (point.x + end.x) / 2, y: (point.y + end.y) / 2)
        let circle = CGAffineTransform(translationX: middle.x, y: middle.y).rotated(by: rotation).scaledBy(x: rx, y: ry)
        let first = atan2(unit.y - center.y, unit.x - center.x)
        var sweep = atan2(-unit.y - center.y, -unit.x - center.x) - first
        if isClockwise, sweep < 0 { sweep += 2 * .pi }
        if !isClockwise, sweep > 0 { sweep -= 2 * .pi }
        path.addRelativeArc(center: center, radius: 1, startAngle: first, delta: sweep, transform: circle)
        point = end
    }

    // MARK: Numbers

    private mutating func skipSeparators() -> Bool {
        while index < text.count, text[index] <= 0x20 || text[index] == UInt8(ascii: ",") { index += 1 }
        return index < text.count
    }

    private mutating func pair(from origin: CGPoint) -> CGPoint {
        let x = number()
        return CGPoint(x: origin.x + x, y: origin.y + number())
    }

    /// The flags of an arc are one digit and may touch the next number.
    private mutating func flag() -> Bool {
        guard skipSeparators() else { return false }
        index += 1
        return text[index - 1] == UInt8(ascii: "1")
    }

    /// `-1.5`, `.5`; a second dot or a sign starts the next number.
    private mutating func number() -> CGFloat {
        guard skipSeparators() else { return 0 }
        let begin = index
        var hasDot = false
        while index < text.count {
            let byte = text[index]
            let isDot = byte == UInt8(ascii: ".")
            let isSign = byte == UInt8(ascii: "-") || byte == UInt8(ascii: "+")
            guard (0x30...0x39).contains(byte) || isDot && !hasDot || isSign && index == begin else { break }
            hasDot = hasDot || isDot
            index += 1
        }
        return CGFloat(Double(String(bytes: text[begin..<index], encoding: .utf8) ?? "") ?? 0)
    }
}

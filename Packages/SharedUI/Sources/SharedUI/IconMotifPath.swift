import CoreGraphics

/// The outlines of the motifs of the icon (#927) as vector paths, in coordinates with y pointing down: the circle,
/// the heart, and the digits 62 taken from the wordmark in `Brand/note62-logo.svg` (no font). The menu bar mark is
/// built from them (`menuBarPath`); the Dock uses rendered images of the same shapes.
public enum IconMotifPath {
    /// The 6 and the 2 of `Brand/note62-logo.svg`, in the units of the logo (each path starts at its own x = 0).
    static let six =
        "M65 28H39V25C39 13 26 13 26 25V41C38 29 66 32 66 56V76C66 94 52 102 33 102C12 102 0 93 0 73V29C0 8 12 -2 34 -2"
        + "Q65 -2 65 28ZM26 60V76C26 87 39 87 39 76V60C39 49 26 49 26 60Z"
    static let two =
        "M0 100V80L31 46Q39 37 39 28C39 13 26 13 26 28V36H0V28C0 6 14 -2 34 -2C55 -2 66 7 66 27Q66 44 49 61L32 79H66V100Z"
    /// Where the 2 starts relative to the 6 in the logo (translate 236 and 306).
    static let twoOffset: CGFloat = 70
    /// The heart in a 100 pt box.
    static let heart =
        "M50 88C20 65 2 48 2 28C2 13 14 2 28 2C38 2 46 8 50 16C54 8 62 2 72 2C86 2 98 13 98 28C98 48 80 65 50 88Z"

    /// The motif `width` wide, centered at `center` (the heart a little lower, so that it looks centered).
    public static func motif(_ motif: IconMotif, center: CGPoint, width: CGFloat) -> CGPath {
        let path = CGMutablePath()
        switch motif {
        case .circle:
            path.addEllipse(
                in: CGRect(x: center.x - width / 2, y: center.y - width / 2, width: width, height: width))
        case .heart:
            let scale = width / 96
            let transform = CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale,
                tx: center.x - 50 * scale, ty: center.y - 45 * scale + 0.04 * width)
            path.addPath(parse(heart), transform: transform)
        case .digits:
            // The two glyphs span x 0...136 and y -2...102 of the logo.
            let scale = width / 136
            let transform = CGAffineTransform(
                a: scale, b: 0, c: 0, d: scale, tx: center.x - 68 * scale, ty: center.y - 50 * scale)
            path.addPath(parse(six), transform: transform)
            let shifted = CGAffineTransform(translationX: twoOffset, y: 0).concatenating(transform)
            path.addPath(parse(two), transform: shifted)
        }
        return path
    }

    /// The mark of the menu bar in a square `side` pt box: the rounded square of the icon with the motif cut out
    /// (fill with the even-odd rule), or the motif alone at the size of the box.
    public static func menuBarPath(_ style: MenuBarIconStyle, side: CGFloat) -> CGPath {
        let center = CGPoint(x: side / 2, y: side / 2)
        let unit = side / 18
        guard style.inSquare else {
            let width =
                switch style.motif {
                case .circle: 16 * unit
                case .heart, .digits: 18 * unit
                }
            return motif(style.motif, center: center, width: width)
        }
        // The whole box: the mark is as big as the icons beside it (#1315).
        let square = CGRect(x: 0, y: 0, width: side, height: side)
        let path = CGMutablePath()
        path.addRoundedRect(in: square, cornerWidth: square.width * 0.3, cornerHeight: square.width * 0.3)
        let hole =
            switch style.motif {
            case .circle: square.width * 0.46
            case .heart: square.width * 8.6 / 15
            case .digits: square.width * 0.7
            }
        path.addPath(motif(style.motif, center: center, width: hole))
        return path
    }

    /// A path of the absolute commands M, L, H, V, C, Q and Z (all the outlines above use).
    static func parse(_ data: String) -> CGPath {
        let path = CGMutablePath()
        var tokens: [String] = []
        var number = ""
        func flush() {
            if !number.isEmpty { tokens.append(number) }
            number = ""
        }
        for character in data {
            if character.isLetter {
                flush()
                tokens.append(String(character))
            } else if character == " " || character == "," {
                flush()
            } else if character == "-", !number.isEmpty {
                flush()
                number = "-"
            } else {
                number.append(character)
            }
        }
        flush()
        var index = 0
        var current = CGPoint.zero
        var command = ""
        func value() -> CGFloat {
            defer { index += 1 }
            return index < tokens.count ? CGFloat(Double(tokens[index]) ?? 0) : 0
        }
        func point() -> CGPoint { CGPoint(x: value(), y: value()) }
        while index < tokens.count {
            if let first = tokens[index].first, first.isLetter {
                command = tokens[index]
                index += 1
            }
            switch command {
            case "M":
                current = point()
                path.move(to: current)
                command = "L"
            case "L":
                current = point()
                path.addLine(to: current)
            case "H":
                current.x = value()
                path.addLine(to: current)
            case "V":
                current.y = value()
                path.addLine(to: current)
            case "C":
                let control1 = point()
                let control2 = point()
                current = point()
                path.addCurve(to: current, control1: control1, control2: control2)
            case "Q":
                let control = point()
                current = point()
                path.addQuadCurve(to: current, control: control)
            case "Z":
                path.closeSubpath()
                command = ""
            default:
                index += 1
            }
        }
        return path
    }
}

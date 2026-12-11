import Foundation

/// A color as four 8-bit components.
public struct RGBA8: Sendable, Hashable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8
    public var alpha: UInt8
}

/// A platform-neutral color in the sRGB color space. The components are gamma-encoded (the usual "web" values)
/// and lie in `0...1`; `alpha` is straight (not premultiplied).
public struct RGBA: Sendable, Hashable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// From 8-bit components (`0...255`).
    public init(red8 red: UInt8, green8 green: UInt8, blue8 blue: UInt8, alpha8 alpha: UInt8 = 255) {
        self.init(
            red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, alpha: Double(alpha) / 255)
    }

    public static let black = RGBA(red: 0, green: 0, blue: 0)
    public static let white = RGBA(red: 1, green: 1, blue: 1)

    /// Parses `#RGB`, `#RRGGBB` or `#RRGGBBAA` (case-insensitive). Returns `nil` for anything else.
    public init?(hex: String) {
        let scalars = Array(hex.unicodeScalars)
        guard scalars.first == "#" else { return nil }
        var digits: [UInt8] = []
        for scalar in scalars.dropFirst() {
            switch scalar.value {
            case 0x30...0x39: digits.append(UInt8(scalar.value - 0x30))
            case 0x41...0x46: digits.append(UInt8(scalar.value - 0x41 + 10))
            case 0x61...0x66: digits.append(UInt8(scalar.value - 0x61 + 10))
            default: return nil
            }
        }
        switch digits.count {
        case 3:
            self.init(red8: digits[0] * 17, green8: digits[1] * 17, blue8: digits[2] * 17)
        case 6:
            self.init(
                red8: digits[0] << 4 | digits[1], green8: digits[2] << 4 | digits[3], blue8: digits[4] << 4 | digits[5])
        case 8:
            self.init(
                red8: digits[0] << 4 | digits[1], green8: digits[2] << 4 | digits[3], blue8: digits[4] << 4 | digits[5],
                alpha8: digits[6] << 4 | digits[7])
        default:
            return nil
        }
    }

    /// The color as `#RRGGBB`, or `#RRGGBBAA` when it is not fully opaque. Components are rounded to 8 bits.
    public var hex: String {
        let bytes = components8
        var result = "#" + RGBA.hexByte(bytes.red) + RGBA.hexByte(bytes.green) + RGBA.hexByte(bytes.blue)
        if bytes.alpha != 255 { result += RGBA.hexByte(bytes.alpha) }
        return result
    }

    /// The components rounded to 8 bits (clamped to `0...255`).
    public var components8: RGBA8 {
        RGBA8(red: RGBA.byte(red), green: RGBA.byte(green), blue: RGBA.byte(blue), alpha: RGBA.byte(alpha))
    }

    static func byte(_ value: Double) -> UInt8 {
        guard value.isFinite else { return 0 }
        return UInt8(min(max((value * 255).rounded(), 0), 255))
    }

    private static func hexByte(_ value: UInt8) -> String {
        let digits = Array("0123456789ABCDEF")
        return String([digits[Int(value >> 4)], digits[Int(value & 15)]])
    }

    /// This color painted over `background`: the standard "source over" composite. The result is opaque when
    /// `background` is.
    public func composited(over background: RGBA) -> RGBA {
        let outAlpha = alpha + background.alpha * (1 - alpha)
        guard outAlpha > 0 else { return RGBA(red: 0, green: 0, blue: 0, alpha: 0) }
        func mixed(_ top: Double, _ bottom: Double) -> Double {
            (top * alpha + bottom * background.alpha * (1 - alpha)) / outAlpha
        }
        return RGBA(
            red: mixed(red, background.red), green: mixed(green, background.green), blue: mixed(blue, background.blue),
            alpha: outAlpha)
    }

    /// The same color with a different alpha.
    public func withAlpha(_ alpha: Double) -> RGBA {
        RGBA(red: red, green: green, blue: blue, alpha: alpha)
    }
}

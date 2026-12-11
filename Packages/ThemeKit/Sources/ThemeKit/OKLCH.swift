import Foundation

/// A color in the Oklab space (Björn Ottosson, 2020, <https://bottosson.github.io/posts/oklab/>), converted from
/// and to linear-light sRGB.
public struct OKLab: Sendable, Hashable {
    public var lightness: Double
    public var a: Double
    public var b: Double

    public init(lightness: Double, a: Double, b: Double) {
        self.lightness = lightness
        self.a = a
        self.b = b
    }
}

/// A color in OKLCH: the polar form of Oklab (`chroma` = `hypot(a, b)`, `hue` in degrees `0..<360`).
public struct OKLCH: Sendable, Hashable {
    public var lightness: Double
    public var chroma: Double
    public var hue: Double

    public init(lightness: Double, chroma: Double, hue: Double) {
        self.lightness = lightness
        self.chroma = chroma
        self.hue = hue
    }

    /// Below this chroma the hue is treated as undefined ("powerless", CSS Color 4) when interpolating.
    static let achromaticChroma = 1e-4

    public init(_ lab: OKLab) {
        let chroma = (lab.a * lab.a + lab.b * lab.b).squareRoot()
        var hue = atan2(lab.b, lab.a) * 180 / .pi
        if hue < 0 { hue += 360 }
        if hue >= 360 { hue -= 360 }
        self.init(lightness: lab.lightness, chroma: chroma, hue: chroma < OKLCH.achromaticChroma ? 0 : hue)
    }

    public var lab: OKLab {
        let radians = hue * .pi / 180
        return OKLab(lightness: lightness, a: chroma * cos(radians), b: chroma * sin(radians))
    }
}

/// Color-space conversions with the reference formulas: the sRGB transfer function (IEC 61966-2-1) and
/// Ottosson's matrices.
public enum ColorSpace {
    /// sRGB (gamma-encoded) to linear light.
    public static func linearize(_ value: Double) -> Double {
        value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    /// Linear light to sRGB (gamma-encoded). Does not clamp.
    public static func encode(_ value: Double) -> Double {
        value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    /// Linear-light sRGB (may be out of gamut) to Oklab.
    public static func oklab(linear rgb: LinearRGB) -> OKLab {
        let (red, green, blue) = (rgb.red, rgb.green, rgb.blue)
        let long = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let medium = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let short = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        return OKLab(
            lightness: 0.2104542553 * long + 0.7936177850 * medium - 0.0040720468 * short,
            a: 1.9779984951 * long - 2.4285922050 * medium + 0.4505937099 * short,
            b: 0.0259040371 * long + 0.7827717662 * medium - 0.8086757660 * short)
    }

    /// Oklab to linear-light sRGB (unclamped; outside `0...1` for colors outside the sRGB gamut).
    public static func linearRGB(_ lab: OKLab) -> LinearRGB {
        let long = pow(lab.lightness + 0.3963377774 * lab.a + 0.2158037573 * lab.b, 3)
        let medium = pow(lab.lightness - 0.1055613458 * lab.a - 0.0638541728 * lab.b, 3)
        let short = pow(lab.lightness - 0.0894841775 * lab.a - 1.2914855480 * lab.b, 3)
        return LinearRGB(
            red: 4.0767416621 * long - 3.3077115913 * medium + 0.2309699292 * short,
            green: -1.2684380046 * long + 2.6097574011 * medium - 0.3413193965 * short,
            blue: -0.0041960863 * long - 0.7034186147 * medium + 1.7076147010 * short)
    }
}

/// Linear-light sRGB components (not gamma-encoded), possibly outside `0...1`.
public struct LinearRGB: Sendable, Hashable {
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

extension RGBA {
    /// The color (alpha ignored) in Oklab.
    public var oklab: OKLab {
        ColorSpace.oklab(
            linear: LinearRGB(
                red: ColorSpace.linearize(red), green: ColorSpace.linearize(green), blue: ColorSpace.linearize(blue)))
    }

    /// The color (alpha ignored) in OKLCH.
    public var oklch: OKLCH { OKLCH(oklab) }

    /// An sRGB color from OKLCH. A color outside the sRGB gamut is gamut-mapped first (see `OKLCH.gamutMapped`).
    public init(_ color: OKLCH, alpha: Double = 1) {
        let rgb = ColorSpace.linearRGB(color.gamutMapped.lab)
        self.init(
            red: min(max(ColorSpace.encode(rgb.red), 0), 1), green: min(max(ColorSpace.encode(rgb.green), 0), 1),
            blue: min(max(ColorSpace.encode(rgb.blue), 0), 1), alpha: alpha)
    }

    /// Mixes two colors in OKLCH: `amount` `0` gives `self`, `1` gives `other` (exactly, without a round trip). The
    /// result is gamut-mapped into sRGB; alpha is interpolated linearly (straight alpha).
    public func mixed(with other: RGBA, amount: Double) -> RGBA {
        let fraction = min(max(amount, 0), 1)
        if fraction == 0 { return self }
        if fraction == 1 { return other }
        let mixedAlpha = alpha + (other.alpha - alpha) * fraction
        return RGBA(oklch.mixed(with: other.oklch, amount: fraction), alpha: mixedAlpha)
    }
}

extension OKLCH {
    /// The tolerance for "inside the sRGB gamut" in linear light (rounding noise of the matrix conversion).
    private static let gamutEpsilon = 1e-6

    func isInSRGBGamut() -> Bool {
        let rgb = ColorSpace.linearRGB(lab)
        let low = -OKLCH.gamutEpsilon
        let high = 1 + OKLCH.gamutEpsilon
        return [rgb.red, rgb.green, rgb.blue].allSatisfy { $0 >= low && $0 <= high }
    }

    /// The color brought into the sRGB gamut: lightness (clamped to `0...1`) and hue are kept and the chroma is
    /// reduced by bisection (40 steps) to the largest value that still fits. Colors already inside are returned
    /// unchanged. This is the "chroma reduction in OKLCH" method of CSS Color 4 without its final delta-E clipping
    /// step: it never changes lightness and hue, only the saturation.
    public var gamutMapped: OKLCH {
        var color = self
        color.lightness = min(max(lightness, 0), 1)
        color.chroma = max(chroma, 0)
        if color.lightness <= 0 || color.lightness >= 1 {
            color.chroma = 0
            return color
        }
        if color.isInSRGBGamut() { return color }
        var low = 0.0
        var high = color.chroma
        for _ in 0..<40 {
            let middle = (low + high) / 2
            var candidate = color
            candidate.chroma = middle
            if candidate.isInSRGBGamut() { low = middle } else { high = middle }
        }
        color.chroma = low
        return color
    }

    /// Linear interpolation between `self` and `other` at `amount` (`0...1`; `0` gives `self`, `1` gives `other`).
    /// Lightness and chroma are interpolated linearly, the hue along the shortest arc. When one color is
    /// achromatic (its hue is undefined), the hue of the other one is used for the whole range.
    public func mixed(with other: OKLCH, amount: Double) -> OKLCH {
        let fraction = min(max(amount, 0), 1)
        let selfPowerless = chroma < OKLCH.achromaticChroma
        let otherPowerless = other.chroma < OKLCH.achromaticChroma
        var hueA = hue
        var hueB = other.hue
        if selfPowerless && !otherPowerless { hueA = hueB }
        if otherPowerless && !selfPowerless { hueB = hueA }
        var delta = hueB - hueA
        if delta > 180 { delta -= 360 }
        if delta < -180 { delta += 360 }
        var mixedHue = (hueA + delta * fraction).truncatingRemainder(dividingBy: 360)
        if mixedHue < 0 { mixedHue += 360 }
        return OKLCH(
            lightness: lightness + (other.lightness - lightness) * fraction,
            chroma: chroma + (other.chroma - chroma) * fraction,
            hue: mixedHue)
    }
}

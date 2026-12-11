import Foundation

/// Contrast according to WCAG 2.x (<https://www.w3.org/TR/WCAG21/#dfn-contrast-ratio>).
public enum Contrast {
    /// The minimum ratio for AA of normal text.
    public static let aaNormalText = 4.5
    /// The minimum ratio for AA of large text and user interface components.
    public static let aaLargeText = 3.0
    /// The minimum ratio for AAA of normal text.
    public static let aaaNormalText = 7.0

    /// Relative luminance (`0...1`) of an sRGB color; alpha is ignored.
    public static func relativeLuminance(_ color: RGBA) -> Double {
        0.2126 * ColorSpace.linearize(color.red) + 0.7152 * ColorSpace.linearize(color.green)
            + 0.0722 * ColorSpace.linearize(color.blue)
    }

    /// The contrast ratio (`1...21`) of two colors. Alpha is ignored; composite translucent colors first
    /// (`RGBA.composited(over:)`).
    public static func ratio(_ first: RGBA, _ second: RGBA) -> Double {
        let a = relativeLuminance(first)
        let b = relativeLuminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// The contrast of `foreground` on `background`. A translucent background is first painted over `base` (the
    /// window background; treated as opaque), then the foreground over that.
    public static func ratio(foreground: RGBA, background: RGBA, over base: RGBA) -> Double {
        let effectiveBackground = background.composited(over: base.withAlpha(1))
        return ratio(foreground.composited(over: effectiveBackground), effectiveBackground)
    }

    /// Whether `ratio` meets WCAG AA (4.5 : 1, or 3 : 1 for large text). The exact value is compared, not a
    /// rounded one.
    public static func meetsAA(_ ratio: Double, largeText: Bool = false) -> Bool {
        ratio >= (largeText ? aaLargeText : aaNormalText)
    }
}

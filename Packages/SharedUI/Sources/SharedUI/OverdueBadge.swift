import SwiftUI
import ThemeKit

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// The colors of the "N overdue" badge in the status bar (#955). The bar has any color a theme gives it (a dark
/// blue one in Modern), so the red text alone can vanish on it. The badge is always framed by a light red outline;
/// when the red text itself does not reach 3 : 1 on the bar, it also gets a light red fill and a dark red text that
/// reads on that fill (4.5 : 1).
public struct OverdueBadgeColors: Equatable, Sendable {
    public var text: RGBA
    /// The light red fill, only when the red text does not read on the bar itself.
    public var fill: RGBA?
    public var outline: RGBA

    static let lightRed = RGBA(red8: 0xFF, green8: 0xB4, blue8: 0xA8)
    static let fillRed = RGBA(red8: 0xFD, green8: 0xE3, blue8: 0xDF)
    private static let darkRed = RGBA(red8: 0x8A, green8: 0x1F, blue8: 0x14)

    /// The red is the original danger text of the appearance that reads better on the bar, not the color of the
    /// palette of the bar: that one is already corrected to white where no red reads.
    public static func resolve(bar: RGBA) -> OverdueBadgeColors {
        let reds = [true, false].map { ThemePalette.dangerRGBA(dark: $0, text: true) }
        let dangerText = reds.max { Contrast.ratio($0, bar) < Contrast.ratio($1, bar) } ?? reds[0]
        if Contrast.ratio(dangerText, bar) >= Contrast.aaLargeText {
            return OverdueBadgeColors(text: dangerText, fill: nil, outline: lightRed.withAlpha(0.7))
        }
        // The same dark red or black, whichever reads on the fill.
        let text = [dangerText, darkRed, .black].first { Contrast.ratio($0, fillRed) >= Contrast.aaNormalText }
        return OverdueBadgeColors(text: text ?? .black, fill: fillRed, outline: lightRed)
    }
}

extension RGBA {
    /// The sRGB components of a SwiftUI color.
    init(_ color: Color) {
        #if canImport(AppKit)
        let native = NSColor(color).usingColorSpace(.sRGB) ?? .black
        self.init(
            red: Double(native.redComponent), green: Double(native.greenComponent), blue: Double(native.blueComponent),
            alpha: Double(native.alphaComponent))
        #else
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        self.init(red: Double(red), green: Double(green), blue: Double(blue), alpha: Double(alpha))
        #endif
    }
}

/// The text of an overdue count with the light red frame. Adds no height: the frame is drawn over the text, so the
/// bar keeps its height (the caller's own padding and height stay as they were).
public struct OverdueBadge<Content: View>: View {
    private let palette: ThemePalette
    private let content: Content

    /// `palette` is the one of the status bar (the app's `chrome`).
    public init(palette: ThemePalette, @ViewBuilder content: () -> Content) {
        self.palette = palette
        self.content = content()
    }

    public var body: some View {
        let colors = OverdueBadgeColors.resolve(bar: RGBA(palette.chrome))
        content
            .foregroundStyle(colors.text.color)
            .padding(.horizontal, 5)
            .background(RoundedRectangle(cornerRadius: 5).fill(colors.fill?.color ?? .clear))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(colors.outline.color, lineWidth: 1))
    }
}

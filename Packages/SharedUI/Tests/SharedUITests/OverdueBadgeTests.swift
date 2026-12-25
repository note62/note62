#if canImport(AppKit)
import CoreGraphics
import SwiftUI
import Testing
import ThemeKit

@testable import SharedUI

/// The "N overdue" badge of the status bar is a light red pill with a dark red text on every bar (#1304).
@MainActor
@Suite("The overdue badge of the status bar")
struct OverdueBadgeTests {
    private static let scale: CGFloat = 4

    /// The pixel of the rendered badge at a point. The content is a bar of 20 x 4 in the text color, so the badge
    /// is 30 x 12 and its middle shows the text color.
    private func pixel(of image: CGImage, atX x: CGFloat, y: CGFloat) throws -> RGBA {
        // Drawn into an sRGB context: the colors are then the ones written in the theme.
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return context != nil
        }
        #expect(drawn)
        let start = (Int(y * Self.scale) * image.width + Int(x * Self.scale)) * 4
        return RGBA(
            red: Double(bytes[start]) / 255, green: Double(bytes[start + 1]) / 255,
            blue: Double(bytes[start + 2]) / 255,
            alpha: Double(bytes[start + 3]) / 255)
    }

    private func expect(_ pixel: RGBA, is hex: String, _ label: String) throws {
        let color = try #require(RGBA(hex: hex))
        let distance = max(abs(pixel.red - color.red), abs(pixel.green - color.green), abs(pixel.blue - color.blue))
        #expect(distance < 0.03 && pixel.alpha > 0.97, "\(label): \(pixel)")
    }

    @Test("Light red fill up to the edge and dark red text in every theme and mode", arguments: Appearance.allCases)
    func theBadgeLooksTheSameEverywhere(appearance: Appearance) throws {
        for theme in [Theme.note62, Theme.studio] {
            let palette = ThemePalette(ActiveTheme(theme: theme, appearance: appearance, accent: nil, options: [:]))
            let renderer = ImageRenderer(
                content: OverdueBadge {
                    // The badge adds no height of its own.
                    Rectangle().frame(width: 20, height: 4).frame(height: 12)
                }
                .background(palette.chrome)
                .environment(\.colorScheme, appearance == .dark ? .dark : .light))
            renderer.scale = Self.scale
            let image = try #require(renderer.cgImage)
            #expect(image.width == 120 && image.height == 48)
            // The edge: an outline would be drawn here.
            try expect(try pixel(of: image, atX: 0.5, y: 6), is: "#FFB4A8", "edge")
            try expect(try pixel(of: image, atX: 3, y: 6), is: "#FFB4A8", "fill")
            try expect(try pixel(of: image, atX: 15, y: 6), is: "#8A1F14", "text")
        }
    }

    @Test("The text reads on the fill (4.5 : 1)")
    func theTextReadsOnTheFill() throws {
        let fill = try #require(RGBA(hex: "#FFB4A8"))
        let text = try #require(RGBA(hex: "#8A1F14"))
        #expect(Contrast.ratio(text, fill) >= Contrast.aaNormalText)
    }
}
#endif

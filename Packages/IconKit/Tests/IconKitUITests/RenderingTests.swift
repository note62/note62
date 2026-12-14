#if canImport(AppKit)
import AppKit
import IconKit
import Testing

@testable import IconKitUI

/// An icon that does not draw anything (an SVG the system cannot read) would be an empty space in the app.
@Suite struct RenderingTests {
    @Test func everyIconDrawsSomething() throws {
        for icon in AppIcon.allCases {
            _ = try #require(icon.svgURL, "\(icon) is not in the bundle")
            let image = icon.nsImage
            #expect(image.size.width > 0 && image.size.height > 0, "\(icon) has no size")
            #expect(image.isTemplate, "\(icon) is not a template")
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: 48, height: 48))
            NSGraphicsContext.restoreGraphicsState()
            var drawn = 0
            for x in 0..<48 {
                for y in 0..<48 where rep.colorAt(x: x, y: y)?.alphaComponent ?? 0 > 0.5 { drawn += 1 }
            }
            // Even the thinnest icon (a dot, a minus) covers a few pixels, and none fills the whole square.
            #expect(drawn >= 8 && drawn < 48 * 48 * 9 / 10, "\(icon) draws \(drawn) pixels")
        }
    }

    /// UIKit reads the icons from the compiled asset catalog (it cannot read a standalone SVG): it must be in the bundle.
    @Test func theAssetCatalogForUIKitIsCompiledIntoTheBundle() {
        #expect(Bundle.module.url(forResource: "Assets", withExtension: "car") != nil)
    }
}
#endif

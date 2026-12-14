#if canImport(AppKit)
import AppKit
import IconKit
import Testing

@testable import IconKitUI

/// An icon that does not draw anything (an SVG the system cannot read) would be an empty space in the app.
@Suite struct RenderingTests {
    @Test func everyIconDrawsSomething() throws {
        for icon in AppIcon.allCases {
            let image = icon.nsImage
            #expect(image.isTemplate, "\(icon) is not a template")
            let rep = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            image.draw(in: NSRect(x: 0, y: 0, width: 48, height: 48))
            NSGraphicsContext.restoreGraphicsState()
            var drawn = false
            for x in 0..<48 where !drawn {
                for y in 0..<48 where rep.colorAt(x: x, y: y)?.alphaComponent ?? 0 > 0.5 {
                    drawn = true
                    break
                }
            }
            #expect(drawn, "\(icon) draws nothing")
        }
    }
}
#endif

#if canImport(AppKit)
import AppKit
import Testing

@testable import SharedUI

/// The images the Mac app puts into the Dock at run time (`DockIconController`) are the icon of `AppIcon.icon`
/// rendered with Icon Composer (`ictool`, light and dark rendition), padded to the 824 pt tile of a 1024 pt icon and
/// stored at 512 px (the Dock draws at most 256 pt, #927); the coordinates below are in the 1024 pt canvas.
/// The dot has to keep its inset shadow in both of them (a flat blue circle is the old icon, #695).
@Suite struct DockIconImageTests {
    private static let catalog = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Apps/Note62-macOS/Assets.xcassets", isDirectory: true)

    private static func bitmap(_ imageSet: String, _ file: String) throws -> NSBitmapImageRep {
        let url = catalog.appendingPathComponent("\(imageSet).imageset/\(file)")
        return try #require(NSBitmapImageRep(data: try Data(contentsOf: url)))
    }

    /// The pixel size of the images in the catalog.
    private static let pixels = 512

    /// Alpha of the pixel at `x`, `y` of a 1024 pt canvas.
    private static func alpha(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Double {
        let scale = Double(rep.pixelsWide) / 1024
        return Double(rep.colorAt(x: Int(Double(x) * scale), y: Int(Double(y) * scale))?.alphaComponent ?? -1)
    }

    /// Brightness (0...1) of the pixel at `x`, `y` of a 1024 pt canvas.
    private static func brightness(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> Double {
        let scale = Double(rep.pixelsWide) / 1024
        let color = rep.colorAt(x: Int(Double(x) * scale), y: Int(Double(y) * scale))?.usingColorSpace(.sRGB)
        return Double(color?.brightnessComponent ?? 0)
    }

    @Test(arguments: [("DockIconLight", "dock-icon-light.png"), ("DockIconDark", "dock-icon-dark.png")])
    func dotHasItsInsetShadow(imageSet: String, file: String) throws {
        let rep = try Self.bitmap(imageSet, file)
        #expect(rep.pixelsWide == Self.pixels && rep.pixelsHigh == Self.pixels)
        // The dot: centre (512, 512), radius about 222 pt in the 824 pt tile. Inside it, the shadow of the
        // inset darkens the upper left.
        let centre = Self.brightness(rep, 512, 512)
        let upperLeft = Self.brightness(rep, 512 - 190, 512 - 100)
        #expect(upperLeft < centre - 0.1, "no shadow at the upper left of the dot: \(upperLeft) vs \(centre)")
    }

    @Test func lightTileIsWhiteAndDarkTileIsDark() throws {
        // Next to the dot, inside the tile (not in the transparent margin around it).
        let light = Self.brightness(try Self.bitmap("DockIconLight", "dock-icon-light.png"), 200, 512)
        let dark = Self.brightness(try Self.bitmap("DockIconDark", "dock-icon-dark.png"), 200, 512)
        #expect(light > 0.9)
        #expect(dark < 0.2)
    }

    /// Every variant (#927) has the size and the transparent margin of the icon.
    @Test func everyVariantIsPaddedLikeTheIcon() throws {
        for name in DockIconStyle.allImageNames {
            let folder = Self.catalog.appendingPathComponent("\(name).imageset")
            let file = try #require(
                try FileManager.default.contentsOfDirectory(atPath: folder.path).first { $0.hasSuffix(".png") })
            let rep = try Self.bitmap(name, file)
            #expect(rep.pixelsWide == Self.pixels && rep.pixelsHigh == Self.pixels, "\(name)")
            #expect(Self.alpha(rep, 20, 20) < 0.01 && Self.alpha(rep, 20, 20) >= 0, "\(name)")
            #expect(Self.alpha(rep, 200, 512) > 0.99, "\(name)")
        }
    }

    @Test func marginAroundTheTileIsTransparent() throws {
        let rep = try Self.bitmap("DockIconLight", "dock-icon-light.png")
        #expect(Self.alpha(rep, 20, 20) < 0.01 && Self.alpha(rep, 20, 20) >= 0)
        #expect(Self.alpha(rep, 512, 512) > 0.99)
    }
}
#endif

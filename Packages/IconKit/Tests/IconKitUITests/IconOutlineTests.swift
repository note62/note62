#if canImport(AppKit)
import AppKit
import IconKit
import SwiftUI
import Testing

@testable import IconKitUI

/// The coverage (alpha, 0 to 1) of an image drawn into a square of `pixels`.
private func coverage(_ image: NSImage, pixels: Int) throws -> [Double] {
    let rep = try #require(
        NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
    return (0..<pixels * pixels).map { Double(rep.colorAt(x: $0 % pixels, y: $0 / pixels)?.alphaComponent ?? 0) }
}

@Suite struct IconOutlineTests {
    /// The reader of the SVG files against the system: with the standard width the outline has to be the same picture.
    @Test func theOutlineOfEveryIconIsThePictureOfItsFile() throws {
        for icon in AppIcon.allCases {
            let path = IconOutline.path(of: icon, lines: .standard, side: 48, flipped: true).cgPath
            let outline = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { _ in
                NSGraphicsContext.current?.cgContext.addPath(path)
                NSGraphicsContext.current?.cgContext.fillPath()
                return true
            }
            let ours = try coverage(outline, pixels: 48)
            let system = try coverage(icon.nsImage(size: 48), pixels: 48)
            let differences = zip(ours, system).map { abs($0 - $1) }
            // The system smooths the edge of every line of the file by itself, the outline is one shape: a pixel where
            // two lines touch differs by a fifth.
            #expect(try #require(differences.max()) < 0.25, "\(icon)")
            #expect(differences.reduce(0, +) / Double(differences.count) < 0.005, "\(icon)")
        }
    }

    @Test func thinIconsHaveLessInkAndBoldOnesMore() throws {
        for icon in AppIcon.allCases {
            let ink = try IconLines.allCases.map {
                try coverage(icon.nsImage(size: 24, lines: $0), pixels: 48).reduce(0, +)
            }
            #expect(ink[0] > 0 && ink[0] < ink[1] && ink[1] < ink[2], "\(icon): \(ink)")
        }
    }

    @Test func theStandardImageIsTheOneOfTheFile() throws {
        for icon in AppIcon.allCases.prefix(20) {
            let given = try coverage(icon.nsImage(size: 16, lines: .standard), pixels: 32)
            #expect(try given == coverage(icon.nsImage(size: 16), pixels: 32))
        }
    }

    @Test func imagesWithOtherLinesAreTemplatesOfTheirSize() {
        for lines in IconLines.allCases {
            let image = AppIcon.trash.nsImage(size: 15, lines: lines)
            #expect(image.isTemplate)
            #expect(image.size == NSSize(width: 15, height: 15))
        }
    }

    @Test func theShapeStaysInTheMiddleOfItsPlace() {
        let square = IconShape(icon: .agent, lines: .bold).path(in: CGRect(x: 0, y: 0, width: 24, height: 24))
        let wide = IconShape(icon: .agent, lines: .bold).path(in: CGRect(x: 10, y: 0, width: 44, height: 24))
        #expect(abs(wide.boundingRect.midX - square.boundingRect.midX - 20) < 0.001)
        #expect(abs(wide.boundingRect.width - square.boundingRect.width) < 0.001)
    }

    /// The view takes the lines of the environment before those of the app.
    @MainActor @Test func theViewDrawsTheLinesOfItsPlace() throws {
        func ink(_ lines: IconLines?) throws -> Double {
            let view = AppIconView(.trash, size: 24).environment(\.iconLines, lines)
            let image = try #require(ImageRenderer(content: view).nsImage)
            return try coverage(image, pixels: 48).reduce(0, +)
        }
        #expect(try ink(.thin) < ink(.standard))
        #expect(try ink(.bold) > ink(.standard))
        #expect(try ink(nil) == ink(.standard))
    }

    /// The icon of a label and of a tab is a plain image: it takes the lines of the app.
    @MainActor @Test func theImageOfALabelHasTheLinesOfTheApp() throws {
        defer { CurrentIconLines.shared.set(.standard) }
        func ink(_ lines: IconLines) throws -> [Double] {
            CurrentIconLines.shared.set(lines)
            return try [AppIcon.trash.labelImage, AppIcon.trash.image].map {
                try coverage(#require(ImageRenderer(content: $0).nsImage), pixels: 48).reduce(0, +)
            }
        }
        let (thin, standard, bold) = try (ink(.thin), ink(.standard), ink(.bold))
        for index in 0..<2 { #expect(thin[index] < standard[index] && standard[index] < bold[index]) }
    }
}
#endif

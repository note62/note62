import CoreGraphics
import Foundation
import ImageIO

/// Builds the PDF of a scan from the images of its pages (docs/09, "Rychlé zachycení"): one page for every image, in
/// the order given, each as wide as an A4 page and as high as the image needs. No UI and no Vision are involved,
/// so it is tested with generated images.
enum ScanPDF {
    /// The width of a page in points (A4).
    static let pageWidth: CGFloat = 595

    /// The PDF, or `nil` when no page can be read as an image.
    static func make(from pages: [Data]) -> Data? {
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output as CFMutableData) else { return nil }
        var first = CGRect(x: 0, y: 0, width: pageWidth, height: pageWidth * 1.4142)
        guard let context = CGContext(consumer: consumer, mediaBox: &first, nil) else { return nil }
        var written = 0
        for data in pages {
            guard let image = decode(data) else { continue }
            let scale = pageWidth / CGFloat(image.width)
            var page = CGRect(x: 0, y: 0, width: pageWidth, height: (CGFloat(image.height) * scale).rounded())
            let box = withUnsafeBytes(of: &page) { Data($0) }
            let info = [kCGPDFContextMediaBox as String: box]
            context.beginPDFPage(info as CFDictionary)
            context.draw(image, in: page)
            context.endPDFPage()
            written += 1
        }
        context.closePDF()
        return written == 0 ? nil : output as Data
    }

    /// The image with its orientation applied (a photo taken sideways is shown upright).
    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

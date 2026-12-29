import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes smaller copies of the pictures a document shows. One at a time, so a page full of photos does not hold all of
/// them decoded.
actor PictureShrinker {
    private static let extensions: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "webp"]

    nonisolated static func handles(_ file: URL) -> Bool {
        extensions.contains(file.pathExtension.lowercased())
    }

    /// The picture at `file`, upright and `maxWidth` pixels wide; `nil` when it is not wider or cannot be read, and the
    /// file is served as it is. The width decides, not the longer side: a tall screenshot stays readable.
    func shrunk(_ file: URL, maxWidth: Int) -> (data: Data, mime: String)? {
        shrunk(maxWidth) { CGImageSourceCreateWithURL(file as CFURL, $0) }
    }

    /// The same for a picture that is only in memory (a protected one).
    func shrunk(_ data: Data, maxWidth: Int) -> (data: Data, mime: String)? {
        shrunk(maxWidth) { CGImageSourceCreateWithData(data as CFData, $0) }
    }

    private func shrunk(_ maxWidth: Int, source: (CFDictionary) -> CGImageSource?) -> (data: Data, mime: String)? {
        autoreleasepool {
            let uncached = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = source(uncached),
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, uncached) as? [CFString: Any],
                let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0
            else { return nil }
            let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let shownWidth = orientation >= 5 ? height : width
            guard shownWidth > maxWidth else { return nil }
            let longest = Double(max(width, height)) * Double(maxWidth) / Double(shownWidth)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, Int(longest.rounded())), kCGImageSourceShouldCache: false,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
            let kind = opaque ? UTType.jpeg : UTType.png
            let output = NSMutableData()
            guard
                let destination = CGImageDestinationCreateWithData(output, kind.identifier as CFString, 1, nil)
            else { return nil }
            let quality = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
            CGImageDestinationAddImage(destination, image, opaque ? quality : nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return (output as Data, opaque ? "image/jpeg" : "image/png")
        }
    }
}

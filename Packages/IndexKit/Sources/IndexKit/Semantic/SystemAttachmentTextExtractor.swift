#if canImport(Vision) && canImport(PDFKit) && canImport(ImageIO) && canImport(CoreGraphics) && canImport(CoreText)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import PDFKit
import Vision

/// Reads the text of attachments with the frameworks of the system (docs/17): images and the pages of PDFs
/// that have no text layer go through Vision, the other pages of a PDF give their text layer (PDFKit). Nothing
/// leaves the process.
public struct SystemAttachmentTextExtractor: AttachmentTextExtractor {
    /// Pages of one PDF that are recognized (pages with a text layer do not count).
    public var maxRecognizedPages = 50
    /// The longer side of a rendered PDF page in pixels.
    public var pageRenderSize = 2_000

    public init() {}

    /// Images with more pixels than this are not read (a decompression bomb, or a panorama that would take gigabytes).
    public var maxImagePixels = 200_000_000
    /// The longer side an image is decoded to; Vision does not need more.
    public var maxImageSide = 4_096

    public func extractText(from url: URL, kind: String, control: ExtractionControl) throws -> ExtractedText? {
        switch kind {
        case "image": return try image(at: url, control: control)
        case "pdf": return try pdf(at: url, control: control)
        default: return nil
        }
    }

    private func image(at url: URL, control: ExtractionControl) throws -> ExtractedText? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int,
            width > 0, height > 0, width * height <= maxImagePixels
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxImageSide,
        ]
        let decoded = autoreleased { CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) }
        guard let decoded else { return nil }
        try check(control)
        return ExtractedText(source: "ocr", text: try autoreleased { try recognize(decoded) })
    }

    private func pdf(at url: URL, control: ExtractionControl) throws -> ExtractedText? {
        guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
        var pages: [String] = []
        var recognized = 0
        var usedOCR = false
        for number in 0..<document.pageCount {
            // Past the time limit the file keeps the text read so far.
            if control.isOverdue { break }
            try check(control)
            try autoreleased {
                guard let page = document.page(at: number) else { return }
                let layer = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if layer.contains(where: { $0.isLetter || $0.isNumber }) {
                    pages.append(layer)
                } else if recognized < maxRecognizedPages, let image = render(page) {
                    recognized += 1
                    usedOCR = true
                    pages.append(try recognize(image))
                }
            }
        }
        return ExtractedText(
            source: usedOCR ? "pdf-ocr" : "pdf-text", text: pages.filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }

    /// Recognizes a few words drawn into a small image: Vision loads its models on the first recognition (on a busy
    /// machine that took minutes, #892), and a blank image would not load the one that reads the text.
    public func prepare() {
        autoreleased {
            guard
                let context = CGContext(
                    data: nil, width: 320, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 64))
            let font = CTFontCreateWithName("Helvetica" as CFString, 28, nil)
            let words = NSAttributedString(
                string: "Note62 search", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            context.textPosition = CGPoint(x: 10, y: 20)
            CTLineDraw(CTLineCreateWithAttributedString(words), context)
            guard let image = context.makeImage() else { return }
            _ = try? recognize(image)
        }
    }

    private func check(_ control: ExtractionControl) throws {
        if control.isCancelled { throw CancellationError() }
    }

    /// Vision and PDFKit make many autoreleased objects; without a pool per page a long file keeps all of them.
    private func autoreleased<T>(_ body: () throws -> T) rethrows -> T {
        #if canImport(ObjectiveC)
        return try autoreleasepool(invoking: body)
        #else
        return try body()
        #endif
    }

    /// A page as a grayscale bitmap on a white background.
    private func render(_ page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let scale = CGFloat(pageRenderSize) / max(box.width, box.height)
        let width = max(1, Int(box.width * scale))
        let height = max(1, Int(box.height * scale))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.origin.x, y: -box.origin.y)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }

    private func recognize(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }
}
#endif

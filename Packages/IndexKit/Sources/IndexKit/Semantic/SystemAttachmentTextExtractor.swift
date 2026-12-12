#if canImport(Vision) && canImport(PDFKit) && canImport(ImageIO) && canImport(CoreGraphics)
    import CoreGraphics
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

        public func extractText(from url: URL, kind: String) throws -> ExtractedText? {
            switch kind {
            case "image": return try image(at: url)
            case "pdf": return try pdf(at: url)
            default: return nil
            }
        }

        private func image(at url: URL) throws -> ExtractedText? {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                CGImageSourceGetCount(source) > 0,
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return nil }
            return ExtractedText(source: "ocr", text: try recognize(image))
        }

        private func pdf(at url: URL) throws -> ExtractedText? {
            guard let document = PDFDocument(url: url), !document.isLocked else { return nil }
            var pages: [String] = []
            var recognized = 0
            var usedOCR = false
            for number in 0..<document.pageCount {
                guard let page = document.page(at: number) else { continue }
                let layer = (page.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if layer.contains(where: { $0.isLetter || $0.isNumber }) {
                    pages.append(layer)
                } else if recognized < maxRecognizedPages, let image = render(page) {
                    recognized += 1
                    usedOCR = true
                    pages.append(try recognize(image))
                }
            }
            return ExtractedText(
                source: usedOCR ? "pdf-ocr" : "pdf-text", text: pages.filter { !$0.isEmpty }.joined(separator: "\n\n"))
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

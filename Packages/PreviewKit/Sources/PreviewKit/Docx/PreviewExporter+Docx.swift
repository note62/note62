import Foundation
import ImageIO
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
import WebKit

extension PreviewExporter {
    /// How wide a diagram is drawn for the file, in CSS pixels per point of the page: three times the size on
    /// the page, which is print resolution at the size Word shows it.
    static let docxSnapshotScale: CGFloat = 3

    /// The loaded note as a Word document (`.docx`). The page is laid out as wide as the text of a Word page, read
    /// into a model (`DocxExtractor`), and the pictures it shows are fetched: images of the vault as they are
    /// (decrypted by the host when protected), diagrams and SVG pictures as PNG snapshots of the page at print
    /// resolution, the same drawing the PDF has. Frontmatter is not in the page; `title` goes to the properties.
    public func docx(title: String) async throws -> Data {
        try await layoutForDocx()
        guard let json = try await controller.callJS(DocxExtractor.script) as? String else {
            throw PreviewExportError.noContent
        }
        let extraction: DocxExtraction
        do { extraction = try DocxExtraction(json: json) } catch { throw PreviewExportError.noContent }
        let images = await docxImages(extraction.images)
        let document = DocxDocument(title: title, language: extraction.language, blocks: extraction.blocks)
        do {
            return try DocxWriter.data(for: document, images: images)
        } catch {
            throw PreviewExportError.printFailed
        }
    }

    /// The page as wide as the text of the Word page and as high as its content, so that every diagram is on screen.
    private func layoutForDocx() async throws {
        let width = (Double(DocxWriter.textWidth) / DocxWriter.twipsPerPixel).rounded()
        let frame = NSRect(x: 0, y: 0, width: width, height: 800)
        controller.webView.frame = frame
        // a page that is not on screen has no animation frames, so a timer gives it the time to lay itself out
        let settle = "await new Promise((r) => setTimeout(r, 60)); return document.documentElement.scrollHeight"
        let height = (try await controller.callJS(settle) as? NSNumber)?.doubleValue ?? 800
        controller.webView.frame = NSRect(x: 0, y: 0, width: width, height: min(max(800, height + 16), 32000))
        _ = try await controller.callJS(settle)
    }

    private func docxImages(_ requests: [DocxExtraction.ImageRequest]) async -> [String: DocxImage] {
        var images: [String: DocxImage] = [:]
        var total = 0
        // what the host decrypts (protected attachments), by address
        let addresses = requests.filter { $0.kind == .file }.map { " src=\"" + Self.escape($0.source) + "\"" }
        let protectedFiles = await protectedImages(in: addresses.joined(), budget: imageBudget)
        for request in requests {
            var data: Data?
            switch request.kind {
            case .file:
                if let root = controller.vaultRoot { data = Self.vaultFile(request.source, root: root)?.bytes }
                if data == nil { data = protectedFiles[request.source]?.bytes }
            case .data:
                data = Self.dataURIBytes(request.source)
            case .snapshot:
                if let frame = request.frame { data = await snapshotPNG(of: frame) }
            }
            guard let data, total + data.count <= imageBudget, let image = Self.docxImage(from: data) else { continue }
            total += image.data.count
            images[request.id] = image
        }
        return images
    }

    /// A PNG of a place of the page, at print resolution. The page is scrolled to the place when it is beyond the
    /// height of the view. `nil` when the place does not fit the view or the page does not give the picture (the
    /// document then has the description of it, it does not lose it silently).
    private func snapshotPNG(of frame: CGRect) async -> Data? {
        let view = controller.webView
        var rect = frame.integral
        guard rect.width >= 1, rect.height >= 1, rect.height <= view.bounds.height else { return nil }
        let top = rect.maxY > view.bounds.height ? max(0, rect.minY - 8) : 0
        let scroll = "window.scrollTo(0, \(top)); await new Promise((r) => setTimeout(r, 60)); return window.scrollY"
        let offset = ((try? await controller.callJS(scroll)) as? NSNumber)?.doubleValue ?? 0
        rect.origin.y -= CGFloat(offset)
        guard view.bounds.contains(rect) else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        // the width is in points and the display multiplies it: three times the page, whatever the display
        let display = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        configuration.snapshotWidth = NSNumber(value: Double(rect.width * Self.docxSnapshotScale / display))
        configuration.afterScreenUpdates = true
        let image: NSImage? = await withCheckedContinuation { continuation in
            view.takeSnapshot(with: configuration) { image, _ in continuation.resume(returning: image) }
        }
        guard let image, let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        return NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
    }
}
#endif

extension PreviewExporter {
    /// The bytes of a `data:` address with base64 content.
    nonisolated static func dataURIBytes(_ address: String) -> Data? {
        guard address.lowercased().hasPrefix("data:"), let comma = address.firstIndex(of: ",") else { return nil }
        let header = address[address.index(address.startIndex, offsetBy: 5)..<comma].lowercased()
        let payload = String(address[address.index(after: comma)...])
        if header.hasSuffix(";base64") { return Data(base64Encoded: payload, options: .ignoreUnknownCharacters) }
        return payload.removingPercentEncoding.map { Data($0.utf8) }
    }

    /// An image the way Word takes it: PNG, JPEG and GIF as they are (when they need no turning), anything else
    /// the system can read (WebP, HEIC, TIFF ...) as PNG. `nil` for what is no image.
    nonisolated static func docxImage(from data: Data) -> DocxImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0
        else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let type = CGImageSourceGetType(source) as String?
        if orientation == 1 {
            if type == UTType.png.identifier {
                return DocxImage(data: data, format: .png, pixelWidth: width, pixelHeight: height)
            }
            if type == UTType.jpeg.identifier {
                return DocxImage(data: data, format: .jpeg, pixelWidth: width, pixelHeight: height)
            }
            if type == UTType.gif.identifier {
                return DocxImage(data: data, format: .gif, pixelWidth: width, pixelHeight: height)
            }
        }
        // turned by its EXIF orientation (Word does not turn it), or a format Word does not read
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return DocxImage(data: output as Data, format: .png, pixelWidth: image.width, pixelHeight: image.height)
    }
}

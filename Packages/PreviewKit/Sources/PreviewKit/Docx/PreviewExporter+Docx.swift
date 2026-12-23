import Foundation
import ImageIO
import UniformTypeIdentifiers

import WebKit

#if os(macOS)
import AppKit
private typealias SnapshotImage = NSImage
#else
import UIKit
private typealias SnapshotImage = UIImage
#endif

extension PreviewExporter {
    /// How wide a diagram is drawn for the file, in CSS pixels per point of the page: three times the size on
    /// the page, which is print resolution at the size Word shows it.
    nonisolated static let docxSnapshotScale: CGFloat = 3

    /// The loaded note as a Word document (`.docx`). The page is laid out as wide as the text of a Word page, read
    /// into a model (`DocxExtractor`), and the pictures it shows are fetched: images of the vault as they are
    /// (decrypted by the host when protected), diagrams and SVG pictures as PNG snapshots of the page at print
    /// resolution, the same drawing the PDF has. Frontmatter is not in the page; `title` goes to the properties.
    /// Everything is bounded by `docxLimits`: what does not fit is left out, with a text in its place.
    public func docx(title: String) async throws -> Data {
        var limits = docxLimits
        if limits == DocxLimits() {
            limits.truncationNotice = Self.localized("docx.truncated")
            limits.imageNotice = Self.localized("docx.imagesOmitted")
        }
        try await layoutForDocx(limits)
        let arguments: [String: Any] = [
            "limits": [
                "maxNodes": limits.maxNodes, "maxDepth": limits.maxDepth, "maxColumns": limits.maxColumns,
                "maxRows": limits.maxRows, "maxImages": limits.maxImages,
            ],
            "labels": ["diagram": Self.localized("docx.diagram")],
        ]
        guard let json = try await controller.callJS(DocxExtractor.script, arguments: arguments) as? String else {
            throw PreviewExportError.noContent
        }
        let extraction: DocxExtraction
        do { extraction = try DocxExtraction(json: json) } catch { throw PreviewExportError.noContent }
        let (images, omitted) = await docxImages(extraction.images, limits)
        // the notices are written by the builder, once and at the end, even when the body is full
        let document = DocxDocument(
            title: title, language: extraction.language, blocks: extraction.blocks,
            truncated: extraction.truncated, imagesOmitted: omitted)
        // the zip is made off the main thread (the document and the images are plain values)
        do {
            return try await Task.detached { try DocxWriter.data(for: document, images: images, limits: limits) }.value
        } catch DocxWriter.WriteError.tooLarge {
            throw PreviewExportError.tooLarge
        } catch {
            throw PreviewExportError.printFailed
        }
    }

    private static func localized(_ key: String) -> String {
        NSLocalizedString(key, bundle: .module, comment: "Text in a Word document that was cut short for its size")
    }

    /// The page as wide as the text of the Word page and as high as its content, but not higher than the largest
    /// snapshot (a taller page is scrolled), so that the view never holds more than the limits allow.
    private func layoutForDocx(_ limits: DocxLimits) async throws {
        let width = (Double(DocxWriter.textWidth) / DocxWriter.twipsPerPixel).rounded()
        controller.webView.frame = CGRect(x: 0, y: 0, width: width, height: 800)
        // a page that is not on screen has no animation frames, so a timer gives it the time to lay itself out
        let settle = "await new Promise((r) => setTimeout(r, 60)); return document.documentElement.scrollHeight"
        let height = (try await controller.callJS(settle) as? NSNumber)?.doubleValue ?? 800
        let limit = Double(max(800, min(limits.maxSnapshotSide, 16_000)))
        controller.webView.frame = CGRect(x: 0, y: 0, width: width, height: min(max(800, height + 16), limit))
        _ = try await controller.callJS(settle)
    }

    /// The pictures of the document. What cannot be taken (over a limit, not readable, not decodable) is not in the
    /// result, and `omitted` says so; the document keeps the description or the file name in its place. The budget is
    /// counted on what goes into the file, after a conversion. Files are read and decoded off the main thread.
    private func docxImages(
        _ requests: [DocxExtraction.ImageRequest], _ limits: DocxLimits
    ) async -> (images: [String: DocxImage], omitted: Bool) {
        var images: [String: DocxImage] = [:]
        var total = 0
        var omitted = false
        var snapshotPixels = 0
        var snapshotTimedOut = false
        // what the host decrypts (protected attachments), by address
        let addresses = requests.filter { $0.kind == .file }.map { " src=\"" + Self.escape($0.source) + "\"" }
        let protectedFiles = await protectedImages(in: addresses.joined(), budget: imageBudget)
        let root = controller.vaultRoot
        let pixels = limits.maxImagePixels
        let longest = imageBudget * 2
        for request in requests {
            var image: DocxImage?
            let source = request.source
            switch request.kind {
            case .file:
                let protected = protectedFiles[source]?.bytes
                image = await Task.detached {
                    let data = root.flatMap { Self.vaultFile(source, root: $0)?.bytes } ?? protected
                    return data.flatMap { Self.docxImage(from: $0, maxPixels: pixels) }
                }.value
            case .data:
                // an address longer than the budget can hold is not even decoded
                image = await Task.detached {
                    guard source.utf8.count <= longest, let data = Self.dataURIBytes(source) else { return nil }
                    return Self.docxImage(from: data, maxPixels: pixels)
                }.value
            case .snapshot:
                var taken: (data: Data, pixels: Int)?
                // after a snapshot that got no answer the page is not trusted again: the rest are skipped
                if let frame = request.frame, !snapshotTimedOut {
                    taken = await snapshotPNG(
                        of: frame, limits, usedPixels: snapshotPixels, timedOut: &snapshotTimedOut)
                }
                if let png = taken?.data {
                    snapshotPixels += taken?.pixels ?? 0
                    image = await Task.detached { Self.docxImage(from: png, maxPixels: pixels) }.value
                }
            }
            guard let image, total + image.data.count <= imageBudget else {
                omitted = true
                continue
            }
            total += image.data.count
            images[request.id] = image
        }
        return (images, omitted)
    }

    /// The snapshot of the view, or `nil` when the page gives none in 15 seconds (a page that does not answer must not
    /// hold the export for ever).
    private static func takeSnapshot(
        _ view: WKWebView, _ configuration: WKSnapshotConfiguration
    ) async -> (image: SnapshotImage?, timedOut: Bool) {
        let answer = SnapshotAnswer()
        return await withCheckedContinuation { continuation in
            answer.continuation = continuation
            view.takeSnapshot(with: configuration) { image, _ in answer.finish(image, timedOut: false) }
            Task {
                try? await Task.sleep(for: .seconds(15))
                answer.finish(nil, timedOut: true)
            }
        }
    }

    /// The largest whole scale (3 at most: print resolution) at which a place of `size` points makes a picture within
    /// the limits of one snapshot, `nil` when even the size of the page does not.
    nonisolated static func snapshotScale(of size: CGSize, _ limits: DocxLimits) -> CGFloat? {
        var scale = docxSnapshotScale
        while scale >= 1 {
            let width = size.width * scale
            let height = size.height * scale
            let fits = max(width, height) <= CGFloat(limits.maxSnapshotSide)
            if fits && width * height <= CGFloat(limits.maxSnapshotPixels) { return scale }
            scale -= 1
        }
        return nil
    }

    /// A PNG of a place of the page, at print resolution, within the limits of a snapshot (a smaller scale for a big
    /// place, nothing when it is too big or when the snapshots together would be). The page is scrolled to the place
    /// when it is beyond the height of the view. `nil` when the picture is not taken: the document then has the
    /// description of it, it does not lose it silently.
    private func snapshotPNG(
        of frame: CGRect, _ limits: DocxLimits, usedPixels: Int, timedOut: inout Bool
    ) async -> (data: Data, pixels: Int)? {
        let view = controller.webView
        var rect = frame.integral
        guard rect.width >= 1, rect.height >= 1, rect.height <= view.bounds.height,
            let scale = Self.snapshotScale(of: rect.size, limits)
        else { return nil }
        let pixels = Int(rect.width * scale * rect.height * scale)
        guard usedPixels + pixels <= limits.maxTotalSnapshotPixels else { return nil }
        let top = rect.maxY > view.bounds.height ? max(0, rect.minY - 8) : 0
        let scroll = "window.scrollTo(0, \(top)); await new Promise((r) => setTimeout(r, 60)); return window.scrollY"
        let offset = ((try? await controller.callJS(scroll)) as? NSNumber)?.doubleValue ?? 0
        rect.origin.y -= CGFloat(offset)
        guard view.bounds.contains(rect) else { return nil }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = rect
        // the width is in points and the display multiplies it: the scale is the one of the page, whatever the display
        #if os(macOS)
        let display = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        #else
        let display = max(view.traitCollection.displayScale, 1)
        #endif
        configuration.snapshotWidth = NSNumber(value: Double(rect.width * scale / display))
        configuration.afterScreenUpdates = true
        let (image, late) = await Self.takeSnapshot(view, configuration)
        if late { timedOut = true }
        // the bitmap and its PNG are freed here, not when the whole export is done
        return autoreleasepool {
            #if os(macOS)
            guard let cgImage = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                cgImage.width * cgImage.height <= limits.maxSnapshotPixels * 2,
                let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
            else { return nil }
            #else
            guard let cgImage = image?.cgImage,
                cgImage.width * cgImage.height <= limits.maxSnapshotPixels * 2,
                let png = image?.pngData()
            else { return nil }
            #endif
            return (png, cgImage.width * cgImage.height)
        }
    }
}

/// Hands the answer of a snapshot to the one who waits for it, once (the answer or the timeout, whichever is first).
private final class SnapshotAnswer: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<(image: SnapshotImage?, timedOut: Bool), Never>?

    func finish(_ image: SnapshotImage?, timedOut: Bool) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        lock.unlock()
        waiting?.resume(returning: (image, timedOut))
    }
}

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
    /// the system can read (WebP, HEIC, TIFF ...) as JPEG, or as PNG when it has transparency. `nil` for what is no image.
    nonisolated static func docxImage(from data: Data, maxPixels: Int = DocxLimits().maxImagePixels) -> DocxImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
            let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue, width > 0, height > 0,
            width <= maxPixels / height  // an image that would take more than the limit to decode is left out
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
        // a photograph stays a JPEG (a PNG of it is several times larger); a picture with transparency is a PNG
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let output = NSMutableData()
        let kind = opaque ? UTType.jpeg : UTType.png
        guard let destination = CGImageDestinationCreateWithData(output, kind.identifier as CFString, 1, nil)
        else { return nil }
        let quality = [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        CGImageDestinationAddImage(destination, image, opaque ? quality : nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return DocxImage(
            data: output as Data, format: opaque ? .jpeg : .png, pixelWidth: image.width, pixelHeight: image.height)
    }
}

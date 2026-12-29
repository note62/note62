import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers

@testable import PreviewKit

/// Photos in a PDF and in print: WebKit decodes a large picture beside the drawing, and prints one that is not decoded
/// yet as an empty place.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(5))) struct PhotosOnPaperTests {
    /// A red photo, a JPEG with some grain. Of this size it was missing in about half of the exports.
    static func photo() throws -> Data {
        let (width, height, block) = (1600, 1200, 4)
        func context(_ width: Int, _ height: Int) throws -> CGContext {
            try #require(
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        }
        let small = try context(width / block, height / block)
        let bytes = try #require(small.data).assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 1
        for y in 0..<small.height {
            for x in 0..<small.width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                bytes[y * small.bytesPerRow + x * 4] = 205 + UInt8(seed >> 24) / 6
                bytes[y * small.bytesPerRow + x * 4 + 1] = 20
                bytes[y * small.bytesPerRow + x * 4 + 2] = 20
            }
        }
        let large = try context(width, height)
        large.interpolationQuality = .none
        large.draw(try #require(small.makeImage()), in: CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(large.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return output as Data
    }

    /// How much of each page is red.
    static func redShares(of file: URL) throws -> [Double] {
        let document = try #require(PDFDocument(url: file))
        return try (0..<document.pageCount).map { index in
            let page = try #require(document.page(at: index)?.pageRef)
            let box = page.getBoxRect(.mediaBox)
            let (width, height) = (Int(box.width / 4), Int(box.height / 4))
            let context = try #require(
                CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: 0.25, y: 0.25)
            context.drawPDFPage(page)
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            let red = (0..<width * height).filter { bytes[$0 * 4] > 150 && bytes[$0 * 4 + 1] < 100 }.count
            return Double(red) / Double(width * height)
        }
    }

    @Test func thePhotoOfANoteIsOnThePaperEveryTime() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("note62-paper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Self.photo().write(to: folder.appendingPathComponent("photo.jpg"))
        var shares: [Double] = []
        for _ in 0..<12 {
            let exporter = PreviewExporter(
                vaultRoot: folder, environment: PreviewEnvironment(), theme: PreviewTheme(), colorScheme: .light)
            try await exporter.loadForPrinting(text: "![](photo.jpg)\n", notePath: "N.md")
            let file = folder.appendingPathComponent("note.pdf")
            try await exporter.writePDF(to: file, title: "t")
            shares.append(try Self.redShares(of: file).reduce(0, +))
        }
        // The photo across the text takes over a third of the page.
        #expect(shares.allSatisfy { $0 > 0.33 }, "\(shares)")
    }

    @Test func aPictureThatNeverComesStopsTheExport() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("note62-paper-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("cipher".utf8).write(to: folder.appendingPathComponent("photo.jpg.n62lock"))
        let exporter = PreviewExporter(
            vaultRoot: folder, environment: PreviewEnvironment(), theme: PreviewTheme(), colorScheme: .light)
        exporter.controller.protectedResourceLoader = { _ in
            try? await Task.sleep(for: .seconds(30))
            return .failed
        }
        try await exporter.controller.renderNow(text: "![](photo.jpg)\n\n![](missing.jpg)\n", notePath: "N.md")
        await #expect(throws: PreviewExportError.noContent) { try await exporter.settlePictures(timeout: 0.3) }
    }

    /// The preparations for the paper must not get into an exported HTML file.
    @Test func anHTMLExportIsNotPreparedForPaper() async throws {
        let exporter = PreviewExporter(
            vaultRoot: nil, environment: PreviewEnvironment(), theme: PreviewTheme(), colorScheme: .light)
        try await exporter.load(text: "![](photo.jpg)\n", notePath: "N.md")
        let html = try await exporter.html(title: "t")
        #expect(html.contains("<img") && !html.contains("decoding=") && !html.contains("visibility: hidden"))
    }

    #if os(macOS)
    /// AppKit prints on another thread, and a timer of WebKit draws the web view on the main thread meanwhile. Both
    /// count the views they go through in one place, which ended the app now and then: nothing may be drawn.
    @Test func theWebViewIsNotDrawnWhileItPrints() async throws {
        let exporter = PreviewExporter(
            vaultRoot: nil, environment: PreviewEnvironment(), theme: PreviewTheme(), colorScheme: .light)
        try await exporter.load(text: "text\n", notePath: "N.md")
        let view = try #require(exporter.controller.webView as? PreviewWebView)
        #expect(view.skippedDraws == 0)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(
            "note62-paper-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: file) }
        for _ in 1...3 { try await exporter.writePDF(to: file, title: "t") }
        #expect(PDFDocument(url: file)?.string?.contains("text") == true)
        // The timer may come after the print.
        for _ in 0..<200 where view.skippedDraws == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(view.skippedDraws > 0)
    }
    #endif
}

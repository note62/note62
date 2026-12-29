import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import Testing
import UniformTypeIdentifiers

@testable import PreviewKit

/// Smaller copies of wide pictures and joined files, for an export of many photos (ADR 0015, J9).
@MainActor
@Suite(.serialized, .timeLimit(.minutes(3))) struct PictureExportTests {
    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "note62-pictures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func write(
        _ width: Int, _ height: Int, to url: URL, type: UTType, isOpaque: Bool = true, orientation: Int = 1
    ) throws {
        let alpha: CGImageAlphaInfo = isOpaque ? .noneSkipLast : .premultipliedLast
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: alpha.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        let properties = [kCGImagePropertyOrientation: orientation] as CFDictionary
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties)
        #expect(CGImageDestinationFinalize(destination))
    }

    private func image(_ data: Data) throws -> CGImage {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    @Test func aWidePictureIsShrunkUprightAndKeepsItsTransparency() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let shrinker = PictureShrinker()

        let photo = folder.appendingPathComponent("photo.jpg")
        try write(3000, 1000, to: photo, type: .jpeg)
        let shrunk = try #require(await shrinker.shrunk(photo, maxWidth: 1500))
        #expect(shrunk.mime == "image/jpeg")
        #expect(try image(shrunk.data).width == 1500)
        #expect(try image(shrunk.data).height == 500)

        // Turned by the camera: 3000 pixels are its height.
        let turned = folder.appendingPathComponent("turned.jpg")
        try write(3000, 1000, to: turned, type: .jpeg, orientation: 6)
        #expect(await shrinker.shrunk(turned, maxWidth: 1500) == nil)
        let upright = try #require(await shrinker.shrunk(turned, maxWidth: 500))
        #expect(try image(upright.data).width == 500)
        #expect(try image(upright.data).height == 1500)

        let clear = folder.appendingPathComponent("clear.png")
        try write(2000, 100, to: clear, type: .png, isOpaque: false)
        let transparent = try #require(await shrinker.shrunk(clear, maxWidth: 1000))
        #expect(transparent.mime == "image/png")
        #expect(![.none, .noneSkipFirst, .noneSkipLast].contains(try image(transparent.data).alphaInfo))
    }

    @Test func aTallScreenshotAndADamagedFileAreServedAsTheyAre() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let tall = folder.appendingPathComponent("tall.png")
        try write(400, 5000, to: tall, type: .png)
        #expect(await PictureShrinker().shrunk(tall, maxWidth: 1600) == nil)
        let damaged = folder.appendingPathComponent("damaged.jpg")
        try Data("no picture".utf8).write(to: damaged)
        #expect(await PictureShrinker().shrunk(damaged, maxWidth: 1600) == nil)
    }

    @Test func theExporterShowsSmallerCopiesOnlyWhenAsked() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try write(3000, 1000, to: folder.appendingPathComponent("photo.jpg"), type: .jpeg)
        for (limit, expected) in [(nil, 3000), (1600, 1600)] as [(Int?, Int)] {
            let exporter = PreviewExporter(
                vaultRoot: folder, environment: PreviewEnvironment(), theme: PreviewTheme(), colorScheme: .light)
            exporter.maxPictureWidth = limit
            // The missing picture must not hold the export.
            try await exporter.loadForPrinting(text: "![](photo.jpg)\n\n![](missing.jpg)\n", notePath: "N.md")
            let width =
                try await exporter.controller.callJS("return document.querySelector('#content img').naturalWidth")
                as? Int
            #expect(width == expected)
        }
    }

    /// A protected photo comes from the memory; it gets smaller like a file.
    @Test func aProtectedPhotoGetsSmallerToo() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let photo = folder.appendingPathComponent("photo.jpg")
        try write(3000, 1000, to: photo, type: .jpeg)
        let data = try Data(contentsOf: photo)
        try FileManager.default.moveItem(at: photo, to: folder.appendingPathComponent("photo.jpg.n62lock"))
        for (limit, expected) in [(nil, 3000), (1600, 1600)] as [(Int?, Int)] {
            let exporter = PreviewExporter(
                vaultRoot: folder, environment: PreviewEnvironment(), theme: PreviewTheme(), colorScheme: .light)
            exporter.maxPictureWidth = limit
            exporter.controller.protectedResourceLoader = { _ in .data(data) }
            try await exporter.loadForPrinting(text: "![](photo.jpg)\n", notePath: "N.md")
            let width =
                try await exporter.controller.callJS("return document.querySelector('#content img').naturalWidth")
                as? Int
            #expect(width == expected)
        }
    }

    @Test func aFileThatIsNoPDFIsNotJoined() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let part = folder.appendingPathComponent("part.pdf")
        let joined = folder.appendingPathComponent("joined.pdf")
        let joiner = try PDFFileJoiner(url: joined, title: "Trip")
        try PrintEmbeddedPDFTests.pdf(pages: 2).write(to: part)
        try joiner.append(part)
        try Data("text".utf8).write(to: part)
        #expect(throws: PreviewExportError.printFailed) { try joiner.append(part) }
        try joiner.finish()
        #expect(PDFDocument(url: joined)?.pageCount == 2)
        #expect(throws: PreviewExportError.printFailed) {
            try PDFFileJoiner(url: folder.appendingPathComponent("empty.pdf"), title: "").finish()
        }
    }
}

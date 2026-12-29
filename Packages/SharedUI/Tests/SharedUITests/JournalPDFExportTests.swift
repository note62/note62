#if os(macOS)
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import PDFKit
import PreviewKit
import Testing
import UniformTypeIdentifiers

@testable import SharedUI

@Suite struct JournalPDFOrderTests {
    @Test func entriesGoByDateAndNumber() throws {
        let paths = [
            "Trip/2026-10-02.md", "Trip/2026-09-30 10.md", "Trip/2026-09-30.md", "Trip/2025-12-31.md",
            "Trip/2026-09-30 Evening.md", "Trip/2026-09-30 2.md",
        ]
        #expect(
            try JournalPDFExport.ordered(paths) == [
                "Trip/2025-12-31.md", "Trip/2026-09-30.md", "Trip/2026-09-30 2.md", "Trip/2026-09-30 10.md",
                "Trip/2026-09-30 Evening.md", "Trip/2026-10-02.md",
            ])
    }

    @Test func whatIsNoReadableEntryIsRefused() {
        #expect(throws: JournalPDFError.noEntries) { try JournalPDFExport.ordered([]) }
        #expect(throws: JournalPDFError.notAnEntry("Trip/Plan.md")) {
            try JournalPDFExport.ordered(["Trip/2026-09-30.md", "Trip/Plan.md"])
        }
        #expect(throws: JournalPDFError.protectedEntry("Trip/2026-10-01.md.n62lock")) {
            try JournalPDFExport.ordered(["Trip/2026-09-30.md", "Trip/2026-10-01.md.n62lock"])
        }
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(5))) struct JournalPDFExportTests {
    private let theme = ActiveTheme(theme: .note62, appearance: .light, accent: nil, options: [:])

    /// A photo of `hue` as a camera of 12 megapixels gives it: a JPEG with some grain.
    private static func photo(hue: Double) throws -> [UInt8] {
        let (width, height, block) = (4032, 3024, 6)
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let small = try #require(
            CGContext(
                data: nil, width: width / block, height: height / block, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let color = try #require(
            NSColor(hue: hue, saturation: 0.9, brightness: 0.9, alpha: 1).usingColorSpace(.sRGB))
        let parts = [color.redComponent, color.greenComponent, color.blueComponent]
        let bytes = try #require(small.data).assumingMemoryBound(to: UInt8.self)
        var seed: UInt32 = 1
        for y in 0..<small.height {
            for x in 0..<small.width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let light = 0.8 + 0.2 * Double(seed >> 24) / 255
                for part in 0..<3 {
                    bytes[y * small.bytesPerRow + x * 4 + part] = UInt8(parts[part] * light * 255)
                }
            }
        }
        context.interpolationQuality = .none
        context.draw(try #require(small.makeImage()), in: CGRect(x: 0, y: 0, width: width, height: height))
        let output = NSMutableData()
        let destination = try #require(
            CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(destination))
        return [UInt8](output as Data)
    }

    /// The photos on a page: the average hue of its colorful points and their share of the page; nil without a photo.
    private static func photos(on page: PDFPage) throws -> (hue: Double, share: Double)? {
        let image = page.thumbnail(of: CGSize(width: 120, height: 170), for: .mediaBox)
        let bitmap = try #require(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
        var sums = (red: 0.0, green: 0.0, blue: 0.0, count: 0.0)
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), color.saturationComponent > 0.5
                else { continue }
                sums.red += color.redComponent
                sums.green += color.greenComponent
                sums.blue += color.blueComponent
                sums.count += 1
            }
        }
        let share = sums.count / Double(bitmap.pixelsWide * bitmap.pixelsHigh)
        guard share > 0.1 else { return nil }
        let color = NSColor(
            srgbRed: sums.red / sums.count, green: sums.green / sums.count, blue: sums.blue / sums.count, alpha: 1)
        return (color.hueComponent, share)
    }

    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) / 1_048_576 : 0
    }

    private func export(
        _ paths: [String], of folder: TempFolder, session: VaultSession, to url: URL, progress: (Int) -> Void = { _ in }
    ) async throws {
        let host = PreviewHost()
        host.attach(session)
        try await host.writeJournalPDF(
            JournalPDFContent(title: "Trip", paths: paths) {
                try String(contentsOf: folder.url.appendingPathComponent($0), encoding: .utf8)
            }, to: url, session: session, theme: theme, progress: progress)
    }

    @Test func tensOfEntriesWithPhotosAreJoinedInOrderAndLimitedMemory() async throws {
        let count = 40
        let folder = try TempFolder()
        // Drawn once and copied. One number of the quantization table differs, so every copy is a picture of its own:
        // Core Graphics writes the same picture into a PDF only once.
        let hue = 0.6
        var photo = try Self.photo(hue: hue)
        let table = try #require(photo.indices.first { photo[$0] == 0xFF && photo[$0 + 1] == 0xDB }) + 5
        let photoBytes = photo.count * count
        for index in 0..<count {
            let day = index < 30 ? "2026-09-\(String(format: "%02d", index + 1))" : "2026-10-\(index - 19)"
            photo[table + 20] = UInt8(10 + index)
            try folder.writeBytes("Trip/attachments/photo\(index).jpg", photo)
            try folder.write("Trip/\(day).md", "Entry number \(index).\n\n![](attachments/photo\(index).jpg)\n")
        }
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let paths = try FileManager.default.contentsOfDirectory(atPath: folder.url.appendingPathComponent("Trip").path)
            .filter { $0.hasSuffix(".md") }.map { "Trip/" + $0 }.shuffled()
        #expect(paths.count == count)
        let url = folder.url.appendingPathComponent("Trip.pdf")

        var memory: [Int] = []
        try await export(paths, of: folder, session: session, to: url) { _ in memory.append(Self.footprint()) }

        #expect(memory.count == count)
        let size = try #require(url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        // Decoded, the photos take 47 MB each; the later three quarters of the entries add their part of the file.
        #expect(try #require(memory[(count / 4)...].max()) - memory[count / 4] < 200, "\(memory)")

        // The smaller JPEGs, not their pixels.
        #expect(size < photoBytes / 2)
        let document = try #require(PDFDocument(url: url))
        #expect(document.pageCount == count)
        #expect(document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "Trip")
        for index in 0..<min(count, document.pageCount) {
            let page = try #require(document.page(at: index))
            #expect(page.string?.contains("Entry number \(index).") == true, "\(index): \(page.string ?? "")")
            let shown = try #require(try autoreleasepool { try Self.photos(on: page) }, "no photo on page \(index)")
            #expect(abs(shown.hue - hue) < 0.02, "page \(index) shows the hue \(shown.hue)")
        }
    }

    @Test func anEntryWithManyPhotosShowsAllOfThem() async throws {
        let count = 12
        let folder = try TempFolder()
        let photo = try Self.photo(hue: 0.3)
        for index in 0..<count { try folder.writeBytes("Trip/attachments/photo\(index).jpg", photo) }
        try folder.write(
            "Trip/2026-09-01.md",
            (0..<count).map { "![](attachments/photo\($0).jpg)" }.joined(separator: "\n\n") + "\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let url = folder.url.appendingPathComponent("Trip.pdf")
        try await export(["Trip/2026-09-01.md"], of: folder, session: session, to: url)

        let document = try #require(PDFDocument(url: url))
        let shares = try (0..<document.pageCount).map { index in
            try Self.photos(on: try #require(document.page(at: index)))?.share ?? 0
        }
        // A photo across the text takes over a third of a page.
        #expect(shares.reduce(0, +) > 0.34 * Double(count), "\(shares)")
    }

    @Test func aLongEntryTakesMorePagesAndWebLinksStay() async throws {
        let folder = try TempFolder()
        let long = (1...120).map { "Line \($0) of a long day." }.joined(separator: "\n\n")
        try folder.write("Trip/2026-09-01.md", "[map](https://example.com/map) and [[2026-09-02]]\n\n" + long)
        try folder.write("Trip/2026-09-02.md", "The second day.\n")
        let session = try await makeIndexedSession(folder)
        defer { session.stop() }
        let url = folder.url.appendingPathComponent("Trip.pdf")
        try await export(["Trip/2026-09-02.md", "Trip/2026-09-01.md"], of: folder, session: session, to: url)

        let document = try #require(PDFDocument(url: url))
        #expect(document.pageCount > 2)
        #expect(document.page(at: document.pageCount - 1)?.string?.contains("The second day.") == true)
        #expect(document.page(at: document.pageCount - 2)?.string?.contains("Line 120") == true)
        let links = (0..<document.pageCount).flatMap { document.page(at: $0)?.annotations ?? [] }.compactMap(\.url)
        #expect(links.map(\.absoluteString) == ["https://example.com/map"])
    }

    @Test func aFailedOrCancelledExportLeavesTheFileThatWasThere() async throws {
        let folder = try TempFolder()
        for day in 1...3 { try folder.write("Trip/2026-09-0\(day).md", "Day \(day)\n") }
        let paths = (1...3).map { "Trip/2026-09-0\($0).md" }
        let url = folder.url.appendingPathComponent("Trip.pdf")
        try Data("old".utf8).write(to: url)
        let temporary = TemporaryExports(root: folder.url.appendingPathComponent("temporary"))
        let make = { (_: String, _: String) in
            PreviewExporter(
                vaultRoot: nil, environment: PreviewEnvironment(), theme: PreviewTheme(), colorScheme: .light)
        }

        await #expect(throws: CocoaError.self) {
            try await JournalPDFExport(temporary: temporary).write(
                JournalPDFContent(title: "Trip", paths: paths) { path in
                    guard path != paths[1] else { throw CocoaError(.fileReadNoSuchFile) }
                    return "text"
                }, to: url, makeExporter: make)
        }
        #expect(try Data(contentsOf: url) == Data("old".utf8))

        let texts = JournalPDFContent(title: "Trip", paths: paths) { _ in "text" }
        let task = Task { @MainActor in
            try await JournalPDFExport(temporary: temporary).write(
                texts, to: url, makeExporter: make,
                progress: { _ in withUnsafeCurrentTask { $0?.cancel() } })
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: url) == Data("old".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.root.path).isEmpty)

        try await JournalPDFExport(temporary: temporary).write(
            texts, to: url, makeExporter: make)
        #expect(PDFDocument(url: url)?.pageCount == 3)
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.root.path).isEmpty)
    }

    /// The caller asks for readable entries only, and nothing protected gets into the file through them, not even
    /// while the vault is unlocked.
    @Test func nothingProtectedIsOpenedForAnExportOfReadableEntries() async throws {
        let folder = try TempFolder()
        try folder.write("Secret.md", "# Secret\n\n![](attachments/pic.png)\n![[plan.csv]]\n")
        try folder.writeBytes("attachments/pic.png", imageBytes("a"))
        try folder.write("attachments/plan.csv", "place,price\nhidden,1\n")
        let session = try await makeLockSession(folder, services: lockServices())
        defer { session.stop() }
        session.lockDeviceID = "mac-test"
        _ = try await session.locks.setUp(password: "pw", withRecovery: false)
        try await session.lockNote("Secret.md")
        try await session.locks.unlock(password: "pw")
        let host = PreviewHost()
        host.attach(session)
        let text = "![](attachments/pic.png)\n\n![[plan.csv]]\n"
        for opens in [true, false] {
            let exporter = try #require(
                host.makeExporter(
                    session: session, note: "2026-09-01.md", text: text, theme: theme, opensProtected: opens))
            let embedded = exporter.controller.environment.embeddedNotes.values
            #expect(embedded.contains { $0.contains("hidden") } == opens)
            let loader = try #require(exporter.controller.protectedResourceLoader)
            let picture = await loader("attachments/pic.png.n62lock")
            #expect((picture == .locked) == !opens)
        }
    }
}
#endif

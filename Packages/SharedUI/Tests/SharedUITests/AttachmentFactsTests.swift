import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import VaultKit

@testable import SharedUI

/// The status bar of an open attachment (docs/09, #917): the text for an image, a photo, a PDF and a text file in
/// Czech and English, what is read from real small files, and the notes that use the file.
@Suite struct AttachmentFactsTests {
    private let cs = Locale(identifier: "cs_CZ")
    private let en = Locale(identifier: "en_US")
    private let utc = TimeZone(identifier: "UTC")!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    private func text(_ facts: AttachmentFacts, _ locale: Locale) -> String {
        AttachmentFactsText.text(facts, locale: locale, calendar: calendar, timeZone: utc).normalizedSpaces
    }

    // MARK: Text

    @Test func imageWithPhotoDate() {
        let facts = AttachmentFacts(
            category: .image, format: "PNG", pixelWidth: 1920, pixelHeight: 1080, byteCount: 245_000,
            modified: date(2026, 12, 12), taken: date(2026, 8, 3))
        #expect(text(facts, cs) == "Image PNG · 1920 × 1080 px · 245 kB · modified 12. 12. 2026 · taken 3. 8. 2026")
        #expect(text(facts, en) == "Image PNG · 1920 × 1080 px · 245 kB · modified 12/12/2026 · taken 8/3/2026")
    }

    @Test func pdfPagesAndSizeFollowTheLanguage() {
        let facts = AttachmentFacts(
            category: .pdf, format: "PDF", pages: 12, byteCount: 1_200_000, modified: date(2026, 12, 12))
        #expect(text(facts, cs) == "PDF · 12 pages · 1,2 MB · modified 12. 12. 2026")
        #expect(text(facts, en) == "PDF · 12 pages · 1.2 MB · modified 12/12/2026")
    }

    @Test func textFileLinesUseTheSeparatorsOfTheLanguage() {
        let facts = AttachmentFacts(
            category: .text, format: "JSON", lines: 12_345, byteCount: 2_500_000, modified: date(2026, 1, 2))
        let czech = text(facts, cs)
        let english = text(facts, en)
        #expect(czech.hasPrefix("JSON · 12 345 lines · 2,5 MB"), "\(czech)")
        #expect(english.hasPrefix("JSON · 12,345 lines · 2.5 MB"), "\(english)")
        #expect(text(AttachmentFacts(category: .text, format: "Text", lines: 3), en) == "Text · 3 lines")
    }

    @Test func missingFactsLeaveTheirPartOut() {
        // Nothing but the kind: no error and no empty part.
        #expect(text(AttachmentFacts(category: .image, format: "HEIC"), en) == "Image HEIC")
        #expect(text(AttachmentFacts(category: .other, format: ""), en) == "File")
        #expect(text(AttachmentFacts(category: .other, format: "ZIP", byteCount: 10), en) == "File ZIP · 10 bytes")
        // Only one side of the size is not a size.
        #expect(text(AttachmentFacts(category: .image, format: "PNG", pixelWidth: 10), en) == "Image PNG")
    }

    @Test func fileOnlyLeavesOutWhatTheNoteBarSaysAlready() {
        let facts = AttachmentFacts(
            category: .text, format: "JSON", lines: 12, byteCount: 2_500_000, modified: date(2026, 1, 2))
        let text = AttachmentFactsText.text(facts, locale: en, calendar: calendar, timeZone: utc, fileOnly: true)
        #expect(text == "2.5 MB · modified 1/2/2026")
    }

    @Test func usageText() {
        #expect(AttachmentFactsText.usage(count: 0, locale: en) == "not used in any note")
        #expect(AttachmentFactsText.usage(count: 1, locale: en).hasPrefix("used in 1 note"))
        #expect(AttachmentFactsText.usage(count: 1234, locale: cs).normalizedSpaces.contains("1 234"))
        #expect(AttachmentFactsText.usage(count: 1234, locale: en).contains("1,234"))
    }

    // MARK: Reading

    private func tempFolder() throws -> TempFolder { try TempFolder() }

    private func writeImage(
        _ url: URL, type: UTType, width: Int, height: Int, properties: [CFString: Any] = [:]
    ) throws {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test func readsAPNGHeader() throws {
        let folder = try tempFolder()
        let url = folder.url.appendingPathComponent("picture.png")
        try writeImage(url, type: .png, width: 64, height: 32)
        let facts = AttachmentFacts.read(at: url, fileName: "picture.png")
        #expect(facts.category == .image && facts.format == "PNG")
        #expect(facts.pixelWidth == 64 && facts.pixelHeight == 32)
        #expect(facts.byteCount == (try Data(contentsOf: url)).count)
        #expect(facts.modified != nil)
        #expect(facts.taken == nil, "no metadata: no photo date, and no error")
    }

    @Test func readsThePhotoDateFromExif() throws {
        let folder = try tempFolder()
        let url = folder.url.appendingPathComponent("photo.jpg")
        try writeImage(
            url, type: .jpeg, width: 40, height: 20,
            properties: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:08:03 14:05:09"]])
        let facts = AttachmentFacts.read(at: url, fileName: "photo.jpg")
        #expect(facts.format == "JPEG")
        let taken = try #require(facts.taken)
        var local = Calendar(identifier: .gregorian)
        local.timeZone = .current
        let parts = local.dateComponents([.year, .month, .day, .hour, .minute, .second], from: taken)
        #expect(parts.year == 2026 && parts.month == 8 && parts.day == 3)
        #expect(parts.hour == 14 && parts.minute == 5 && parts.second == 9)
    }

    @Test func exifDateParsing() throws {
        let utc = TimeZone(identifier: "UTC")!
        let plain = try #require(AttachmentFacts.exifDate("2026:08:03 14:05:09", timeZone: utc))
        #expect(plain.timeIntervalSince1970 == 1_785_765_909)
        let offset = try #require(AttachmentFacts.exifDate("2026:08:03 14:05:09", offset: "+02:00", timeZone: utc))
        #expect(offset.timeIntervalSince(plain) == -7200)
        #expect(AttachmentFacts.exifDate("0000:00:00 00:00:00") == nil)
        #expect(AttachmentFacts.exifDate("not a date") == nil)
        #expect(AttachmentFacts.exifDate("2026:13:40 10:00:00") == nil)
    }

    @Test func readsThePagesOfAPDF() throws {
        let folder = try tempFolder()
        let url = folder.url.appendingPathComponent("doc.pdf")
        var box = CGRect(x: 0, y: 0, width: 200, height: 200)
        let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
        for _ in 0..<3 {
            context.beginPDFPage(nil)
            context.endPDFPage()
        }
        context.closePDF()
        let facts = AttachmentFacts.read(at: url, fileName: "doc.pdf")
        #expect(facts.category == .pdf && facts.pages == 3)
        #expect(facts.byteCount != nil)
    }

    @Test func countsTheLinesOfATextFile() throws {
        let folder = try tempFolder()
        try folder.write("a.json", "{\n  \"a\": 1\n}\n")
        try folder.write("b.txt", "one\ntwo")
        try folder.write("c.csv", "")
        func lines(_ name: String) throws -> Int? {
            AttachmentFacts.read(at: folder.url.appendingPathComponent(name), fileName: name).lines
        }
        #expect(try lines("a.json") == 3, "a newline at the end does not start a line")
        #expect(try lines("b.txt") == 2)
        #expect(try lines("c.csv") == 0)
        let facts = AttachmentFacts.read(at: folder.url.appendingPathComponent("a.json"), fileName: "a.json")
        #expect(facts.category == .text && facts.format == "JSON")
    }

    @Test func aMissingOrUnreadableFileGivesOnlyTheKind() throws {
        let folder = try tempFolder()
        let facts = AttachmentFacts.read(at: folder.url.appendingPathComponent("gone.png"), fileName: "gone.png")
        #expect(facts.category == .image && facts.format == "PNG")
        #expect(facts.pixelWidth == nil && facts.byteCount == nil && facts.modified == nil)
        try folder.write("broken.png", "this is not a png")
        let broken = AttachmentFacts.read(at: folder.url.appendingPathComponent("broken.png"), fileName: "broken.png")
        #expect(broken.pixelWidth == nil && broken.taken == nil)
        #expect(text(broken, en).hasPrefix("Image PNG"))
    }

    @Test func aProtectedAttachmentIsReadByItsNameOnly() throws {
        let folder = try tempFolder()
        try folder.write("photo.jpg.n62lock", "encrypted bytes")
        let facts = AttachmentFacts.read(
            at: folder.url.appendingPathComponent("photo.jpg.n62lock"), fileName: "photo.jpg.n62lock",
            readsContent: false)
        #expect(facts == AttachmentFacts(category: .image, format: "JPEG"))
    }

    @Test func aBigTextFileIsNotReadForItsLines() throws {
        let folder = try tempFolder()
        let url = folder.url.appendingPathComponent("big.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(AttachmentFacts.lineCountLimit + 1))  // a sparse file, nothing is written
        try handle.close()
        let started = Date()
        let facts = AttachmentFacts.read(at: url, fileName: "big.log")
        #expect(facts.lines == nil && facts.byteCount == AttachmentFacts.lineCountLimit + 1)
        #expect(Date().timeIntervalSince(started) < 1)
    }

    // MARK: Notes that use the file

    @MainActor @Test(.timeLimit(.minutes(2))) func theSessionListsTheNotesThatUseAnAttachment() async throws {
        let folder = try tempFolder()
        try folder.write("Zahrada.md", "# Zahrada plán\n\n![[plan.png]]\n")
        try folder.write("Sub/Dum.md", "# Dům\n\n[plán](../attachments/plan.png)\n")
        try folder.write("Jina.md", "# Jiná\n\nBez přílohy.\n")
        try folder.writeBytes("attachments/plan.png", [1, 2, 3])
        let vault = try Vault.open(at: folder.url)
        let location = folder.url.deletingLastPathComponent().appendingPathComponent("index-" + UUID().uuidString)
        let session = VaultSession(vault: vault, indexLocation: .directory(location))
        await session.start()
        defer { session.stop() }
        await session.waitForIndex()

        let users = await session.notesUsingAttachment("attachments/plan.png")
        #expect(users.map(\.path) == ["Sub/Dum.md", "Zahrada.md"])
        #expect(users.map(\.title) == ["Dům", "Zahrada plán"])
        #expect(await session.notesUsingAttachment("attachments/none.png").isEmpty)
        let facts = await session.attachmentFacts(for: "attachments/plan.png")
        #expect(facts.category == .image && facts.byteCount == 3)
    }
}

private extension String {
    /// The separators of the languages are no-break spaces; the tests compare them as plain ones.
    var normalizedSpaces: String {
        replacingOccurrences(of: "\u{A0}", with: " ").replacingOccurrences(of: "\u{202F}", with: " ")
    }
}

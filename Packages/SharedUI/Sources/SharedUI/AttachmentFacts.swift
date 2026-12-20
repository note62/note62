import CoreGraphics
import Foundation
import ImageIO
import LockKit
import VaultKit

/// What the status bar says about an open attachment (docs/09): the kind, the size of the picture, the pages of a PDF,
/// the lines of a text file, the size of the file and its dates. Anything that cannot be found out is `nil`: the part
/// is left out, it is never an error. ``read(at:fileName:)`` reads only the head of a file (the header of an image,
/// the cross-reference table of a PDF, a stream of bytes for the lines), never decodes a whole picture.
public struct AttachmentFacts: Sendable, Equatable {
    public enum Category: Sendable, Equatable {
        case image, pdf, text, other
    }

    public var category: Category
    /// The format as it is written in the bar: `PNG`, `JSON`, `Text`; empty when the file has no extension.
    public var format: String
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    public var pages: Int?
    public var lines: Int?
    public var byteCount: Int?
    public var modified: Date?
    /// When the photo was taken (EXIF `DateTimeOriginal`), when the file says so.
    public var taken: Date?

    public init(
        category: Category, format: String, pixelWidth: Int? = nil, pixelHeight: Int? = nil, pages: Int? = nil,
        lines: Int? = nil, byteCount: Int? = nil, modified: Date? = nil, taken: Date? = nil
    ) {
        self.category = category
        self.format = format
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.pages = pages
        self.lines = lines
        self.byteCount = byteCount
        self.modified = modified
        self.taken = taken
    }

    /// Files above this size are not read for their lines: a huge log must not hold the status bar back.
    static let lineCountLimit = 16 * 1024 * 1024

    private static let textFormats: [String: String] = [
        "txt": "Text", "text": "Text", "log": "Text", "md": "Markdown", "markdown": "Markdown", "csv": "CSV",
        "tsv": "TSV", "json": "JSON", "yaml": "YAML", "yml": "YAML", "xml": "XML", "html": "HTML", "htm": "HTML",
        "ini": "INI", "toml": "TOML", "mmd": "Mermaid", "mermaid": "Mermaid", "puml": "PlantUML",
        "plantuml": "PlantUML", "svg": "SVG",
    ]

    private static let imageFormats: [String: String] = [
        "jpg": "JPEG", "jpeg": "JPEG", "tif": "TIFF", "tiff": "TIFF", "heif": "HEIF", "heic": "HEIC",
    ]

    /// The facts of the file at `url`; `fileName` says what it is (a protected attachment is what its plain name says).
    /// With `readsContent` false (a protected attachment is encrypted on disk) only the kind is known.
    public static func read(at url: URL, fileName: String, readsContent: Bool = true) -> AttachmentFacts {
        let plain = LockedAttachment.plainName(of: fileName) ?? fileName
        let ext = (plain as NSString).pathExtension.lowercased()
        var facts = category(ofExtension: ext)
        guard readsContent else { return facts }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        facts.byteCount = values?.fileSize
        facts.modified = values?.contentModificationDate
        switch facts.category {
        case .image: readImage(at: url, into: &facts)
        case .pdf: facts.pages = pageCount(at: url)
        case .text:
            if let size = facts.byteCount, size <= lineCountLimit { facts.lines = lineCount(at: url) }
        case .other: break
        }
        return facts
    }

    static func category(ofExtension ext: String) -> AttachmentFacts {
        if ext == "pdf" { return AttachmentFacts(category: .pdf, format: "PDF") }
        if AttachmentKind.imageExtensions.contains(ext), ext != "svg" {
            return AttachmentFacts(category: .image, format: imageFormats[ext] ?? ext.uppercased())
        }
        if let format = textFormats[ext] { return AttachmentFacts(category: .text, format: format) }
        return AttachmentFacts(category: .other, format: ext.uppercased())
    }

    // MARK: Reading

    private static func readImage(at url: URL, into facts: inout AttachmentFacts) {
        // Only the properties: ImageIO reads the header and the metadata, it does not decode the picture.
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any]
        else { return }
        var width = properties[kCGImagePropertyPixelWidth] as? Int
        var height = properties[kCGImagePropertyPixelHeight] as? Int
        // A photo turned by its orientation is shown with the sides swapped.
        if let orientation = properties[kCGImagePropertyOrientation] as? Int, (5...8).contains(orientation) {
            swap(&width, &height)
        }
        facts.pixelWidth = width
        facts.pixelHeight = height
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let offset = exif?[kCGImagePropertyExifOffsetTimeOriginal] as? String
        if let text = exif?[kCGImagePropertyExifDateTimeOriginal] as? String {
            facts.taken = exifDate(text, offset: offset)
        }
    }

    /// `2026:08:03 14:05:09` is written without a time zone, so it is the local time (unless `OffsetTimeOriginal` says
    /// `+02:00`). A zero date or a text that is not a date is no date.
    static func exifDate(_ text: String, offset: String? = nil, timeZone: TimeZone = .current) -> Date? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(whereSeparator: { ":  ".contains($0) })
            .compactMap { Int($0) }
        guard parts.count == 6, parts[0] > 1900 else { return nil }
        var zone = timeZone
        if let offset, let seconds = offsetSeconds(offset), let named = TimeZone(secondsFromGMT: seconds) {
            zone = named
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let components = DateComponents(
            year: parts[0], month: parts[1], day: parts[2], hour: parts[3], minute: parts[4], second: parts[5])
        guard components.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: components)
    }

    private static func offsetSeconds(_ text: String) -> Int? {
        let value = text.trimmingCharacters(in: .whitespaces)
        guard value.count == 6, let sign = value.first, sign == "+" || sign == "-",
            let hours = Int(value.dropFirst().prefix(2)), let minutes = Int(value.suffix(2))
        else { return nil }
        return (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)
    }

    private static func pageCount(at url: URL) -> Int? {
        guard let document = CGPDFDocument(url as CFURL) else { return nil }
        let count = document.numberOfPages
        return count > 0 ? count : nil
    }

    /// The lines of a file in blocks of 64 kB: an empty file has none and a newline at the end does not start another
    /// one (the same as the status bar counts a note). `nil` when the file cannot be read or the work is cancelled.
    static func lineCount(at url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var count = 0
        var last: UInt8?
        while true {
            if Task.isCancelled { return nil }
            guard let block = try? handle.read(upToCount: 64 * 1024), !block.isEmpty else { break }
            for byte in block where byte == UInt8(ascii: "\n") { count += 1 }
            last = block.last
        }
        guard let last else { return 0 }
        return last == UInt8(ascii: "\n") ? count : count + 1
    }
}

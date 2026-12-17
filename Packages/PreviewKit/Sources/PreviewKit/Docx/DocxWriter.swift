import Foundation
import ZIPFoundation

/// An image of the document, as the file the document will hold.
public struct DocxImage: Sendable, Equatable {
    public enum Format: String, Sendable {
        case png, jpeg, gif

        var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    }

    public var data: Data
    public var format: Format
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(data: Data, format: Format, pixelWidth: Int, pixelHeight: Int) {
        self.data = data
        self.format = format
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

/// The files of a `.docx` (Office Open XML, ECMA-376), before they are zipped. Tests read the parts.
public struct DocxPackage: Sendable {
    public var files: [(name: String, data: Data)]
    var created: Date
    var limit = DocxLimits().maxPackageBytes

    /// The text of a part, `nil` when the package has no such file.
    public func text(of name: String) -> String? {
        files.first { $0.name == name }.flatMap { String(data: $0.data, encoding: .utf8) }
    }

    /// The zip archive. `[Content_Types].xml` comes first, as Word writes it.
    public func archive() throws -> Data {
        // what is zipped is in memory, so the size of what goes in is bounded
        guard files.reduce(0, { $0 + $1.data.count }) <= limit else { throw DocxWriter.WriteError.tooLarge }
        let archive = try Archive(data: Data(), accessMode: .create)
        for file in files {
            try archive.addEntry(
                with: file.name, type: .file, uncompressedSize: Int64(file.data.count), modificationDate: created,
                compressionMethod: .deflate,
                provider: { position, size in file.data.subdata(in: Int(position)..<(Int(position) + size)) })
        }
        guard let data = archive.data else { throw DocxWriter.WriteError.archiveFailed }
        return data
    }
}

/// Writes a note as a Word document (docs/04, "Export a tisk"). A pure function of the document and its
/// pictures: no page, no file system, no UI. The structure is Word's own: styles for headings, quotes and code,
/// real lists with numbering, tables with a header row, pictures in the text.
public enum DocxWriter {
    public enum WriteError: Error { case archiveFailed, tooLarge }

    /// The width of the text on the page in twentieths of a point (A4 with margins of 2 cm).
    static let textWidth = 9638
    /// What one level of a list or a quote shifts the text by (1 cm), the hanging indent of a marker.
    static let levelIndent = 567
    static let hanging = 340
    static let emuPerPixel = 9525.0
    static let twipsPerPixel = 15.0

    /// The `.docx` file.
    public static func data(
        for document: DocxDocument, images: [String: DocxImage] = [:], limits: DocxLimits = DocxLimits(),
        date: Date = Date()
    ) throws -> Data {
        try package(for: document, images: images, limits: limits, date: date).archive()
    }

    public static func package(
        for document: DocxDocument, images: [String: DocxImage] = [:], limits: DocxLimits = DocxLimits(),
        date: Date = Date()
    ) -> DocxPackage {
        let builder = DocxBuilder(images: images, limits: limits)
        let body = builder.body(
            document.blocks, truncated: document.truncated, imagesOmitted: document.imagesOmitted)
        let language = document.language.filter { $0.isLetter || $0 == "-" }
        var files: [(name: String, data: Data)] = []
        func add(_ name: String, _ text: String) { files.append((name, Data(text.utf8))) }
        add("[Content_Types].xml", builder.contentTypes())
        add("_rels/.rels", rootRelationships)
        add("docProps/core.xml", coreProperties(title: document.title, date: date))
        add("docProps/app.xml", appProperties)
        add("word/document.xml", documentXML(body: body))
        add("word/_rels/document.xml.rels", builder.relationships())
        add("word/styles.xml", DocxStyles.xml(language: language))
        add("word/numbering.xml", builder.numberingXML())
        add("word/settings.xml", settingsXML)
        for media in builder.media { files.append(("word/media/" + media.name, media.data)) }
        return DocxPackage(files: files, created: date, limit: limits.maxPackageBytes)
    }

    // MARK: parts

    static let namespaces =
        "xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" "
        + "xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" "
        + "xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" "
        + "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" "
        + "xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\""

    static let header = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"

    static func documentXML(body: String) -> String {
        header + "<w:document \(namespaces)><w:body>\(body)"
            + "<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/>"
            + "<w:pgMar w:top=\"1134\" w:right=\"1134\" w:bottom=\"1134\" w:left=\"1134\" w:header=\"709\" "
            + "w:footer=\"709\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>"
    }

    static let rootRelationships =
        header
        + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
        + "<Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/>"
        + "<Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/>"
        + "<Relationship Id=\"rId3\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties\" Target=\"docProps/app.xml\"/>"
        + "</Relationships>"

    static func coreProperties(title: String, date: Date) -> String {
        let stamp = ISO8601DateFormatter().string(from: date)
        return header
            + "<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" "
            + "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:dcterms=\"http://purl.org/dc/terms/\" "
            + "xmlns:dcmitype=\"http://purl.org/dc/dcmitype/\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\">"
            + "<dc:title>\(DocxXML.escape(title))</dc:title>"
            + "<dcterms:created xsi:type=\"dcterms:W3CDTF\">\(stamp)</dcterms:created>"
            + "<dcterms:modified xsi:type=\"dcterms:W3CDTF\">\(stamp)</dcterms:modified></cp:coreProperties>"
    }

    static let appProperties =
        header
        + "<Properties xmlns=\"http://schemas.openxmlformats.org/officeDocument/2006/extended-properties\">"
        + "<Application>Note62</Application></Properties>"

    static let settingsXML =
        header + "<w:settings \(namespaces)><w:zoom w:percent=\"100\"/><w:defaultTabStop w:val=\"709\"/>"
        + "<w:characterSpacingControl w:val=\"doNotCompress\"/></w:settings>"
}

/// Escaping of text for XML.
enum DocxXML {
    /// Text safe for an element or an attribute: markup characters escaped, characters XML 1.0 does not allow dropped.
    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x9, 0xA, 0xD, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF:
                switch scalar {
                case "&": result += "&amp;"
                case "<": result += "&lt;"
                case ">": result += "&gt;"
                case "\"": result += "&quot;"
                default: result.unicodeScalars.append(scalar)
                }
            default:
                continue
            }
        }
        return result
    }
}

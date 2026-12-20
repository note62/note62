import Foundation

/// A note as the Word writer sees it: blocks of text with their formatting (docs/04, "Export a tisk"). It is
/// what the page of the preview says about itself (`DocxExtractor`), so embedded notes, tasks, views and
/// diagrams are already in it; the writer (`DocxWriter`) knows nothing about the page.
public struct DocxDocument: Sendable, Equatable {
    /// The title in the properties of the document.
    public var title: String
    /// BCP 47 tag of the language of the text (spell checking in Word), empty when unknown.
    public var language: String
    public var blocks: [DocxBlock]
    /// The text was cut short before it was read into `blocks`; the notice stands at the end.
    public var truncated: Bool
    /// A picture was left out; its notice stands at the very end, after the one of the cut text.
    public var imagesOmitted: Bool

    public init(
        title: String, language: String = "", blocks: [DocxBlock], truncated: Bool = false, imagesOmitted: Bool = false
    ) {
        self.title = title
        self.language = language
        self.blocks = blocks
        self.truncated = truncated
        self.imagesOmitted = imagesOmitted
    }
}

/// A piece of text with its formatting.
public struct DocxRun: Sendable, Equatable {
    public var text: String
    public var bold = false
    public var italic = false
    public var strike = false
    public var underline = false
    public var highlight = false
    /// Inline code (a monospaced font with a background).
    public var code = false
    public var superscript = false
    public var `subscript` = false
    /// Task metadata (due date, priority, ...): gray text.
    public var muted = false
    /// The address of a hyperlink (`http`, `https`, `mailto`).
    public var link: String?

    public init(
        _ text: String, bold: Bool = false, italic: Bool = false, strike: Bool = false, underline: Bool = false,
        highlight: Bool = false, code: Bool = false, superscript: Bool = false, subscript: Bool = false,
        muted: Bool = false, link: String? = nil
    ) {
        self.text = text
        self.bold = bold
        self.italic = italic
        self.strike = strike
        self.underline = underline
        self.highlight = highlight
        self.code = code
        self.superscript = superscript
        self.subscript = `subscript`
        self.muted = muted
        self.link = link
    }
}

/// A picture in a line of text. `width` and `height` are in CSS pixels (96 per inch) as the page showed it; a
/// missing one follows from the other and the proportions of the picture.
public struct DocxPicture: Sendable, Equatable {
    /// The key of the image in the images given to the writer.
    public var id: String
    public var width: Double?
    public var height: Double?
    /// What stands in the place of the picture when its file is not there.
    public var alt: String

    public init(id: String, width: Double? = nil, height: Double? = nil, alt: String = "") {
        self.id = id
        self.width = width
        self.height = height
        self.alt = alt
    }
}

public enum DocxInline: Sendable, Equatable {
    case run(DocxRun)
    case lineBreak
    case picture(DocxPicture)
}

public enum DocxAlignment: String, Sendable, Equatable {
    case left, center, right, justify
}

public struct DocxListItem: Sendable, Equatable {
    /// A task: the glyph of its state is in the text, the item has no bullet.
    public var isTask: Bool
    public var blocks: [DocxBlock]

    public init(isTask: Bool = false, blocks: [DocxBlock]) {
        self.isTask = isTask
        self.blocks = blocks
    }
}

public struct DocxTableCell: Sendable, Equatable {
    public var blocks: [DocxBlock]
    public var alignment: DocxAlignment?
    /// A cell of the header (`<th>`): bold, with a background.
    public var isHeader: Bool
    public var columnSpan: Int

    public init(
        blocks: [DocxBlock], alignment: DocxAlignment? = nil, isHeader: Bool = false, columnSpan: Int = 1
    ) {
        self.blocks = blocks
        self.alignment = alignment
        self.isHeader = isHeader
        self.columnSpan = max(1, columnSpan)
    }
}

public struct DocxTableRow: Sendable, Equatable {
    /// The row repeats at the top of every page (the `<thead>` of the table).
    public var isHeader: Bool
    public var cells: [DocxTableCell]

    public init(isHeader: Bool = false, cells: [DocxTableCell]) {
        self.isHeader = isHeader
        self.cells = cells
    }
}

public struct DocxTable: Sendable, Equatable {
    /// The widths of the columns in percent, as the preview lays them out (`<colgroup>`); empty for the automatic ones.
    public var columnWidths: [Double]
    public var rows: [DocxTableRow]
    /// The columns run from the right (`w:bidiVisual`), as the table right to left in the preview.
    public var rightToLeft: Bool

    public init(columnWidths: [Double] = [], rows: [DocxTableRow], rightToLeft: Bool = false) {
        self.columnWidths = columnWidths
        self.rows = rows
        self.rightToLeft = rightToLeft
    }
}

public indirect enum DocxBlock: Sendable, Equatable {
    /// `rightToLeft`: the paragraph is written right to left (the direction the preview gave it, docs/04).
    case paragraph([DocxInline], alignment: DocxAlignment?, rightToLeft: Bool = false)
    case heading(level: Int, [DocxInline], rightToLeft: Bool = false)
    /// A block of code: one paragraph per line.
    case code(String)
    case quote([DocxBlock])
    /// A callout: the color name of the palette (`CalloutVocabulary.colors`), the title and the content.
    case callout(color: String, title: [DocxInline], blocks: [DocxBlock], titleRightToLeft: Bool = false)
    case list(ordered: Bool, start: Int, items: [DocxListItem])
    case table(DocxTable)
    case rule
}

extension DocxBlock {
    /// A plain paragraph of one run.
    public static func text(_ text: String) -> DocxBlock { .paragraph([.run(DocxRun(text))], alignment: nil) }
}

/// What the page of the preview says: the document and the pictures it needs. The page gives a JSON text
/// (`DocxExtractor.script`), which is read here.
struct DocxExtraction {
    /// A picture of the page the host has to fetch.
    struct ImageRequest {
        enum Kind {
            /// A file of the vault, by the address the page has for it (`note62://vault/…`).
            case file
            /// A `data:` address.
            case data
            /// Something only the page can draw (a diagram, an SVG picture): a snapshot of the element.
            case snapshot
        }

        var id: String
        var kind: Kind
        var source: String
        /// The place of the element on the page, in CSS pixels, for a snapshot.
        var frame: CGRect?
    }

    var blocks: [DocxBlock]
    var images: [ImageRequest]
    var language: String
    /// The page was larger than the limits of the extraction, and was read only in part.
    var truncated: Bool

    enum ReadError: Error { case malformed }

    init(json: String) throws {
        guard let data = json.data(using: .utf8),
            let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let blocks = root["blocks"] as? [[String: Any]]
        else { throw ReadError.malformed }
        self.blocks = blocks.compactMap(Self.block)
        language = root["lang"] as? String ?? ""
        truncated = (root["truncated"] as? NSNumber)?.boolValue ?? false
        images = (root["images"] as? [[String: Any]] ?? []).compactMap { entry in
            guard let id = entry["id"] as? String, let source = entry["src"] as? String else { return nil }
            let kind: ImageRequest.Kind
            switch entry["kind"] as? String {
            case "snapshot": kind = .snapshot
            case "data": kind = .data
            default: kind = .file
            }
            var frame: CGRect?
            if kind == .snapshot, let box = entry["rect"] as? [Double], box.count == 4 {
                frame = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
            }
            return ImageRequest(id: id, kind: kind, source: source, frame: frame)
        }
    }

    // MARK: reading

    private static func int(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }
    private static func double(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }
    private static func flag(_ value: Any?) -> Bool { (value as? NSNumber)?.boolValue ?? false }

    static func inlines(_ value: Any?) -> [DocxInline] {
        (value as? [[String: Any]] ?? []).compactMap { entry in
            switch entry["t"] as? String {
            case "br": return .lineBreak
            case "img":
                guard let id = entry["id"] as? String else { return nil }
                return .picture(
                    DocxPicture(
                        id: id, width: double(entry["w"]), height: double(entry["h"]),
                        alt: entry["alt"] as? String ?? ""))
            default:
                guard let text = entry["s"] as? String else { return nil }
                func flag(_ key: String) -> Bool { (entry[key] as? NSNumber)?.boolValue ?? false }
                return .run(
                    DocxRun(
                        text, bold: flag("b"), italic: flag("i"), strike: flag("st"), underline: flag("u"),
                        highlight: flag("hl"), code: flag("c"), superscript: flag("sup"), subscript: flag("sub"),
                        muted: flag("mu"), link: entry["link"] as? String))
            }
        }
    }

    static func blocks(_ value: Any?) -> [DocxBlock] {
        (value as? [[String: Any]] ?? []).compactMap(block)
    }

    static func block(_ entry: [String: Any]) -> DocxBlock? {
        switch entry["t"] as? String {
        case "p":
            return .paragraph(
                inlines(entry["i"]), alignment: (entry["align"] as? String).flatMap(DocxAlignment.init(rawValue:)),
                rightToLeft: flag(entry["rtl"]))
        case "h":
            return .heading(
                level: min(6, max(1, int(entry["level"]) ?? 1)), inlines(entry["i"]), rightToLeft: flag(entry["rtl"]))
        case "code":
            return .code(entry["text"] as? String ?? "")
        case "quote":
            return .quote(blocks(entry["b"]))
        case "callout":
            return .callout(
                color: entry["color"] as? String ?? "blue", title: inlines(entry["title"]), blocks: blocks(entry["b"]),
                titleRightToLeft: flag(entry["trtl"]))
        case "list":
            let items = (entry["items"] as? [[String: Any]] ?? []).map {
                DocxListItem(isTask: ($0["task"] as? NSNumber)?.boolValue ?? false, blocks: blocks($0["b"]))
            }
            return .list(
                ordered: (entry["ordered"] as? NSNumber)?.boolValue ?? false, start: int(entry["start"]) ?? 1,
                items: items)
        case "table":
            let rows = (entry["rows"] as? [[String: Any]] ?? []).map { row in
                DocxTableRow(
                    isHeader: (row["head"] as? NSNumber)?.boolValue ?? false,
                    cells: (row["cells"] as? [[String: Any]] ?? []).map { cell in
                        DocxTableCell(
                            blocks: blocks(cell["b"]),
                            alignment: (cell["align"] as? String).flatMap(DocxAlignment.init(rawValue:)),
                            isHeader: (cell["th"] as? NSNumber)?.boolValue ?? false,
                            columnSpan: int(cell["span"]) ?? 1)
                    })
            }
            let widths = (entry["widths"] as? [Any] ?? []).compactMap(double)
            return .table(DocxTable(columnWidths: widths, rows: rows, rightToLeft: flag(entry["rtl"])))
        case "hr":
            return .rule
        default:
            return nil
        }
    }
}

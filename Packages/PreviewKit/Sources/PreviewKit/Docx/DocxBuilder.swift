import Foundation

/// Where the writer is in the document: what the blocks around add to the paragraphs inside.
struct DocxContext {
    /// The shift of the text from the left margin (lists, quotes), in twentieths of a point.
    var indent = 0
    /// How many lists the block is in (the level of the next list).
    var listDepth = 0
    /// The width the content has (the page, or a cell).
    var width = DocxWriter.textWidth
    /// Inside a quote: the style of its paragraphs.
    var quote = false
    /// Inside a callout: the color of its bar.
    var calloutColor: String?
    /// The text is bold (a title, the header of a table).
    var bold = false
    /// The alignment of the paragraphs (a cell of a table).
    var alignment: DocxAlignment?
}

/// Builds the XML of the body, and collects what the other parts need (numbering, relationships, pictures).
final class DocxBuilder {
    struct Media {
        var name: String
        var data: Data
    }

    private let images: [String: DocxImage]
    var media: [Media] = []
    private var mediaByID: [String: String] = [:]
    var imageRelationships: [(id: String, target: String)] = []
    private var hyperlinks: [String: String] = [:]
    var hyperlinkOrder: [(id: String, url: String)] = []
    private var nextRelationship = 10
    private var nextPicture = 1
    var usedFormats: Set<DocxImage.Format> = []

    /// A numbering of a list: one `w:num` for every list of the note, so that every ordered list starts anew.
    struct NumberingInstance {
        var kind: Int  // 0 bullets, 1 numbers, 2 tasks
        var start: Int
        var level: Int
    }
    var numberings: [NumberingInstance] = []

    let limits: DocxLimits
    /// How much XML the paragraphs have written, and whether something was left out for the limit.
    fileprivate var written = 0
    fileprivate(set) var truncated = false

    init(images: [String: DocxImage], limits: DocxLimits = DocxLimits()) {
        self.images = images
        self.limits = limits
    }

    /// Over the limit of the body: what comes next is left out.
    private var isFull: Bool {
        truncated = truncated || written > limits.maxBodyBytes
        return written > limits.maxBodyBytes
    }

    // MARK: blocks

    /// `truncated` and `imagesOmitted` come from reading the page. Each notice is written once, at the end, even when
    /// the body is full (the notice of the pictures does not depend on the room left).
    func body(_ blocks: [DocxBlock], truncated cut: Bool = false, imagesOmitted: Bool = false) -> String {
        var xml = sequence(blocks, DocxContext())
        if truncated || cut { xml += notice(limits.truncationNotice, after: xml) }
        if imagesOmitted { xml += notice(limits.imageNotice, after: xml) }
        // Word wants a paragraph after a table at the end.
        if xml.hasSuffix("</w:tbl>") { xml += "<w:p/>" }
        return xml
    }

    private func sequence(_ blocks: [DocxBlock], _ context: DocxContext) -> String {
        var xml = ""
        var previous: DocxBlock?
        for block in blocks {
            if isFull { break }
            var gap = false
            switch previous {
            case .table?, .code?, .callout?: gap = true
            default: break
            }
            let written = self.block(block, context, gapBefore: gap)
            // two tables in a row would merge into one (decided by what is written, a table may be inside a list)
            if written.hasPrefix("<w:tbl>"), xml.hasSuffix("</w:tbl>") { xml += "<w:p/>" }
            xml += written
            previous = block
        }
        return xml
    }

    private func block(_ block: DocxBlock, _ context: DocxContext, gapBefore: Bool) -> String {
        switch block {
        case .paragraph(let inlines, let alignment, let rightToLeft):
            var properties = ParagraphProperties(context, rightToLeft: rightToLeft)
            if let alignment { properties.alignment = alignment }
            if gapBefore { properties.spaceBefore = 120 }
            return paragraph(inlines, properties, context)
        case .heading(let level, let inlines, let rightToLeft):
            var properties = ParagraphProperties(context, rightToLeft: rightToLeft)
            properties.style = "Heading\(min(6, max(1, level)))"
            return paragraph(inlines, properties, context)
        case .code(let text):
            return code(text, context)
        case .quote(let children):
            var inner = context
            inner.indent += DocxWriter.levelIndent
            inner.width -= DocxWriter.levelIndent
            inner.quote = true
            return sequence(children, inner)
        case .callout(let color, let title, let children, let titleRightToLeft):
            var inner = context
            inner.calloutColor = color
            var properties = ParagraphProperties(inner, rightToLeft: titleRightToLeft)
            if gapBefore { properties.spaceBefore = 120 }
            var titleContext = inner
            titleContext.bold = true
            var xml = ""
            if !title.isEmpty || children.isEmpty { xml += paragraph(title, properties, titleContext) }
            xml += sequence(children, inner)
            return xml
        case .list(let ordered, let start, let items):
            return list(ordered: ordered, start: start, items: items, context)
        case .table(let table):
            return self.table(table, context)
        case .rule:
            return
                "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"BFC5CC\"/></w:pBdr>"
                + "<w:spacing w:before=\"120\" w:after=\"120\"/>"
                + (context.indent > 0 ? "<w:ind w:left=\"\(context.indent)\"/>" : "") + "</w:pPr></w:p>"
        }
    }

    // MARK: paragraphs

    struct ParagraphProperties {
        var style: String?
        var numbering: (id: Int, level: Int)?
        var indent: Int
        var hanging = 0
        var alignment: DocxAlignment?
        var spaceBefore: Int?
        var spaceAfter: Int?
        var calloutColor: String?
        /// `w:bidi`: the paragraph runs right to left; Word reads its indents and alignment from that side (`w:left` is
        /// the start of the line).
        var rightToLeft = false

        init(_ context: DocxContext, rightToLeft: Bool = false) {
            self.rightToLeft = rightToLeft
            indent = context.indent
            alignment = context.alignment
            calloutColor = context.calloutColor
            if context.calloutColor != nil {
                style = "Callout"
            } else if context.quote {
                style = "Quote"
            }
        }

        var xml: String {
            var xml = ""
            if let style { xml += "<w:pStyle w:val=\"\(style)\"/>" }
            if let numbering {
                xml += "<w:numPr><w:ilvl w:val=\"\(numbering.level)\"/><w:numId w:val=\"\(numbering.id)\"/></w:numPr>"
            }
            if let color = calloutColor {
                let hex = DocxBuilder.calloutBar(color)
                xml += "<w:pBdr><w:left w:val=\"single\" w:sz=\"24\" w:space=\"8\" w:color=\"\(hex)\"/></w:pBdr>"
                xml += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\(DocxBuilder.calloutTint(color))\"/>"
            }
            // the order of the schema: after the shading, before the spacing
            if rightToLeft { xml += "<w:bidi/>" }
            if spaceBefore != nil || spaceAfter != nil {
                xml += "<w:spacing"
                if let spaceBefore { xml += " w:before=\"\(spaceBefore)\"" }
                if let spaceAfter { xml += " w:after=\"\(spaceAfter)\"" }
                xml += "/>"
            }
            if indent > 0 || hanging > 0 {
                xml += "<w:ind w:left=\"\(indent)\""
                if hanging > 0 { xml += " w:hanging=\"\(hanging)\"" }
                xml += "/>"
            }
            if let alignment {
                xml += "<w:jc w:val=\"\(alignment == .justify ? "both" : alignment.rawValue)\"/>"
            }
            return xml.isEmpty ? "" : "<w:pPr>\(xml)</w:pPr>"
        }
    }

    private func paragraph(
        _ inlines: [DocxInline], _ properties: ParagraphProperties, _ context: DocxContext
    ) -> String {
        // the content is bounded as it is written: past the budget of the body the rest of the paragraph is left out
        var content = ""
        for item in inlines {
            if written + content.utf8.count > limits.maxBodyBytes { truncated = true; break }
            content += inline(item, context)
        }
        let xml = "<w:p>" + properties.xml + content + "</w:p>"
        written += xml.utf8.count
        return xml
    }

    private func inline(_ inline: DocxInline, _ context: DocxContext) -> String {
        switch inline {
        case .lineBreak:
            return "<w:r><w:br/></w:r>"
        case .run(let run):
            return self.run(run, bold: context.bold)
        case .picture(let picture):
            return self.picture(picture, context)
        }
    }

    private func run(_ source: DocxRun, bold: Bool) -> String {
        var run = source
        run.text = fitted(run.text)
        guard !run.text.isEmpty else { return "" }
        var properties = ""
        if run.link != nil {
            properties += "<w:rStyle w:val=\"Hyperlink\"/>"
        } else if run.code {
            properties += "<w:rStyle w:val=\"InlineCode\"/>"
        }
        if run.bold || bold { properties += "<w:b/><w:bCs/>" }
        if run.italic { properties += "<w:i/><w:iCs/>" }
        if run.strike { properties += "<w:strike/>" }
        if run.muted { properties += "<w:color w:val=\"6E7781\"/>" }
        if run.highlight { properties += "<w:highlight w:val=\"yellow\"/>" }
        if run.underline && run.link == nil { properties += "<w:u w:val=\"single\"/>" }
        if run.superscript {
            properties += "<w:vertAlign w:val=\"superscript\"/>"
        } else if run.subscript {
            properties += "<w:vertAlign w:val=\"subscript\"/>"
        }
        let runXML =
            "<w:r>" + (properties.isEmpty ? "" : "<w:rPr>\(properties)</w:rPr>") + Self.text(run.text) + "</w:r>"
        guard let link = run.link else { return runXML }
        return "<w:hyperlink r:id=\"\(relationship(forLink: link))\" w:history=\"1\">\(runXML)</w:hyperlink>"
    }

    /// The content of runs: text, tabs and line breaks.
    static func text(_ text: String) -> String {
        var xml = ""
        var chunk = ""
        func flush() {
            guard !chunk.isEmpty else { return }
            xml += "<w:t xml:space=\"preserve\">\(DocxXML.escape(chunk))</w:t>"
            chunk = ""
        }
        for character in text {
            switch character {
            case "\t":
                flush()
                xml += "<w:tab/>"
            case "\n", "\r\n", "\r":
                flush()
                xml += "<w:br/>"
            default:
                chunk.append(character)
            }
        }
        flush()
        return xml
    }

    private func code(_ text: String, _ context: DocxContext) -> String {
        var lines = text.components(separatedBy: .newlines)
        if lines.count > 1, lines.last == "" { lines.removeLast() }
        var xml = ""
        for (index, line) in lines.enumerated() {
            var properties = ParagraphProperties(context)
            properties.style = "Code"
            properties.calloutColor = nil
            properties.alignment = nil
            if index == lines.count - 1 { properties.spaceAfter = 160 }
            // an empty line keeps its height: a paragraph without a run has the height of its mark
            if isFull { break }
            let shown = fitted(line)
            if shown.isEmpty, !line.isEmpty { break }
            let run = shown.isEmpty ? "" : "<w:r>\(Self.text(shown))</w:r>"
            let paragraph = "<w:p>" + properties.xml + run + "</w:p>"
            written += paragraph.utf8.count
            xml += paragraph
        }
        return xml
    }

    // MARK: lists

    private func list(ordered: Bool, start: Int, items: [DocxListItem], _ context: DocxContext) -> String {
        let level = min(8, context.listDepth)
        let bulletsOrNumbers = numbering(kind: ordered ? 1 : 0, start: start, level: level)
        var taskNumbering: Int?
        var xml = ""
        var inner = context
        inner.listDepth += 1
        // the text of an item is one level in from where the list starts (a nested list starts at the text of its item)
        let textIndent = context.indent + DocxWriter.levelIndent
        for item in items {
            if isFull { break }
            var id = bulletsOrNumbers
            if item.isTask {
                if taskNumbering == nil { taskNumbering = numbering(kind: 2, start: 1, level: level) }
                id = taskNumbering ?? id
            }
            var blocks = item.blocks
            // an item that does not start with text (it starts with a code block or a list) still has its marker
            var first = true
            if let head = blocks.first {
                switch head {
                case .paragraph, .heading: break
                default: blocks.insert(.paragraph([], alignment: nil), at: 0)
                }
            } else {
                blocks = [.paragraph([], alignment: nil)]
            }
            var after = inner
            after.indent = textIndent
            for block in blocks {
                if !first, isFull { break }
                if first, case .paragraph(let inlines, let alignment, let rightToLeft) = block {
                    var properties = ParagraphProperties(context, rightToLeft: rightToLeft)
                    properties.numbering = (id, level)
                    properties.indent = textIndent
                    properties.hanging = DocxWriter.hanging
                    if let alignment { properties.alignment = alignment }
                    xml += paragraph(inlines, properties, inner)
                } else if first, case .heading(let headingLevel, let inlines, let rightToLeft) = block {
                    var properties = ParagraphProperties(context, rightToLeft: rightToLeft)
                    properties.style = "Heading\(min(6, max(1, headingLevel)))"
                    properties.numbering = (id, level)
                    properties.indent = textIndent
                    properties.hanging = DocxWriter.hanging
                    xml += paragraph(inlines, properties, inner)
                } else {
                    var nested = after
                    nested.width = context.width - (textIndent - context.indent)
                    let written = self.block(block, nested, gapBefore: false)
                    // two tables in a row would merge into one, in an item too
                    if written.hasPrefix("<w:tbl>"), xml.hasSuffix("</w:tbl>") { xml += "<w:p/>" }
                    xml += written
                }
                first = false
            }
        }
        return xml
    }

    // MARK: tables

    private func table(_ table: DocxTable, _ context: DocxContext) -> String {
        // a table without a row is not a table of Word
        guard !isFull, table.rows.contains(where: { !$0.cells.isEmpty }) else { return "" }
        // the size of the table is bounded by the limits, whatever the cells say (a `colspan` of a million)
        let maxColumns = max(1, limits.maxColumns)
        let rows = table.rows.prefix(limits.maxRows).map {
            DocxTableRow(isHeader: $0.isHeader, cells: Array($0.cells.prefix(maxColumns)))
        }
        if rows.count < table.rows.count { truncated = true }
        let columns = max(
            1,
            min(
                maxColumns,
                rows.map { $0.cells.reduce(0) { min(maxColumns, $0 + min($1.columnSpan, maxColumns)) } }.max() ?? 1))
        let available = max(1200, context.width)
        var grid: [Int]
        let fixed = table.columnWidths.count == columns && table.columnWidths.allSatisfy { $0 > 0 }
        if fixed {
            let total = table.columnWidths.reduce(0, +)
            grid = table.columnWidths.map { Int((Double(available) * $0 / total).rounded()) }
            // the rounding does not change the width of the table
            grid[columns - 1] += available - grid.reduce(0, +)
        } else {
            grid = Array(repeating: available / columns, count: columns)
        }
        var xml = "<w:tbl><w:tblPr><w:tblStyle w:val=\"TableGrid\"/>" + (table.rightToLeft ? "<w:bidiVisual/>" : "")
        xml += "<w:tblW w:w=\"\(grid.reduce(0, +))\" w:type=\"dxa\"/>"
        if context.indent > 0 { xml += "<w:tblInd w:w=\"\(context.indent)\" w:type=\"dxa\"/>" }
        if fixed { xml += "<w:tblLayout w:type=\"fixed\"/>" }
        xml += "<w:tblLook w:val=\"0420\" w:firstRow=\"1\" w:lastRow=\"0\" w:firstColumn=\"0\" w:lastColumn=\"0\" "
        xml += "w:noHBand=\"0\" w:noVBand=\"1\"/></w:tblPr><w:tblGrid>"
        xml += grid.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined() + "</w:tblGrid>"
        // the markup of the table counts toward the size of the body too (the text of the cells counts as it is written)
        written += xml.utf8.count
        for (index, row) in rows.enumerated() {
            if index > 0, isFull { break }
            let rowStart = xml.utf8.count
            var contentBytes = 0
            xml +=
                "<w:tr>"
                + (row.isHeader ? "<w:trPr><w:cantSplit/><w:tblHeader/></w:trPr>" : "<w:trPr><w:cantSplit/></w:trPr>")
            var column = 0
            for cell in row.cells {
                let span = min(cell.columnSpan, columns - column)
                guard span > 0 else { break }
                let width = grid[column..<(column + span)].reduce(0, +)
                column += span
                xml += "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>"
                if span > 1 { xml += "<w:gridSpan w:val=\"\(span)\"/>" }
                let header = cell.isHeader || row.isHeader
                if header { xml += "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"F1F3F5\"/>" }
                xml += "</w:tcPr>"
                var inner = DocxContext()
                inner.width = max(600, width - 216)
                inner.bold = header
                inner.alignment = cell.alignment
                var written = sequence(cell.blocks, inner)
                contentBytes += written.utf8.count
                // a cell ends with a paragraph, whatever its content wrote (nothing, or a table in a list or a quote)
                if written.isEmpty || written.hasSuffix("</w:tbl>") { written += "<w:p/>" }
                xml += written
                xml += "</w:tc>"
            }
            // a row of fewer cells than the grid is filled up
            if column < columns {
                let width = grid[column...].reduce(0, +)
                xml +=
                    "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>"
                    + "<w:gridSpan w:val=\"\(columns - column)\"/></w:tcPr><w:p/></w:tc>"
            }
            xml += "</w:tr>"
            self.written += xml.utf8.count - rowStart - contentBytes
        }
        return xml + "</w:tbl>"
    }

    // MARK: pictures

    private func picture(_ picture: DocxPicture, _ context: DocxContext) -> String {
        guard let image = images[picture.id], image.pixelWidth > 0, image.pixelHeight > 0 else {
            return picture.alt.isEmpty ? "" : run(DocxRun(picture.alt), bold: context.bold)
        }
        let (cx, cy) = Self.pictureExtent(picture, image, width: context.width)
        let relationship = imageRelationship(for: picture.id, image)
        let number = nextPicture
        nextPicture += 1
        let name = "image\(number)"
        let description = DocxXML.escape(picture.alt)
        return
            "<w:r><w:drawing><wp:inline distT=\"0\" distB=\"0\" distL=\"0\" distR=\"0\"><wp:extent cx=\"\(cx)\" cy=\"\(cy)\"/>"
            + "<wp:docPr id=\"\(number)\" name=\"\(name)\" descr=\"\(description)\"/>"
            + "<wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect=\"1\"/></wp:cNvGraphicFramePr>"
            + "<a:graphic><a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><pic:pic>"
            + "<pic:nvPicPr><pic:cNvPr id=\"\(number)\" name=\"\(name)\" descr=\"\(description)\"/><pic:cNvPicPr/></pic:nvPicPr>"
            + "<pic:blipFill><a:blip r:embed=\"\(relationship)\"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>"
            + "<pic:spPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"\(cx)\" cy=\"\(cy)\"/></a:xfrm>"
            + "<a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic>"
            + "</wp:inline></w:drawing></w:r>"
    }

    /// An image is in the file once, however many times the note shows it.
    private func imageRelationship(for id: String, _ image: DocxImage) -> String {
        if let known = mediaByID[id] { return known }
        let relationship = "rId\(nextRelationship)"
        nextRelationship += 1
        let name = "image\(media.count + 1).\(image.format.fileExtension)"
        media.append(Media(name: name, data: image.data))
        usedFormats.insert(image.format)
        imageRelationships.append((relationship, "media/" + name))
        mediaByID[id] = relationship
        return relationship
    }

    private func relationship(forLink url: String) -> String {
        if let known = hyperlinks[url] { return known }
        let id = "rId\(nextRelationship)"
        nextRelationship += 1
        hyperlinks[url] = id
        hyperlinkOrder.append((id, url))
        return id
    }

}

extension DocxBuilder {
    /// One long text is cut at what the body has room for (a character takes at least a byte), and the cut is
    /// remembered. Runs of paragraphs (also in quotes, callouts and cells) and lines of code both go through here.
    fileprivate func fitted(_ text: String) -> String {
        let room = max(0, limits.maxBodyBytes - written)
        guard text.utf8.count > room else { return text }
        truncated = true
        return String(text.prefix(room))
    }
}

import Foundation

/// The parts of the package that the body only has to be consistent with: numbering, relationships, content types.
extension DocxBuilder {
    /// A new numbering (`w:num`) and its id.
    func numbering(kind: Int, start: Int, level: Int) -> Int {
        numberings.append(NumberingInstance(kind: kind, start: min(32767, max(0, start)), level: level))
        return numberings.count
    }

    /// An italic paragraph with a notice (a table before it needs a paragraph between).
    func notice(_ text: String, after xml: String) -> String {
        let separator = xml.hasSuffix("</w:tbl>") ? "<w:p/>" : ""
        return separator + "<w:p><w:r><w:rPr><w:i/><w:iCs/></w:rPr>\(Self.text(text))</w:r></w:p>"
    }

    func numberingXML() -> String {
        let bulletGlyphs = ["\u{2022}", "\u{25E6}", "\u{25AA}"]
        let numberFormats = ["decimal", "lowerLetter", "lowerRoman"]
        func abstract(_ id: Int, _ kind: Int) -> String {
            var xml = "<w:abstractNum w:abstractNumId=\"\(id)\"><w:multiLevelType w:val=\"hybridMultilevel\"/>"
            for level in 0..<9 {
                let format: String
                let text: String
                switch kind {
                case 0:
                    format = "bullet"
                    text = bulletGlyphs[level % 3]
                case 1:
                    format = numberFormats[level % 3]
                    text = "%\(level + 1)."
                default:
                    format = "none"
                    text = ""
                }
                xml += "<w:lvl w:ilvl=\"\(level)\"><w:start w:val=\"1\"/><w:numFmt w:val=\"\(format)\"/>"
                if kind == 2 { xml += "<w:suff w:val=\"nothing\"/>" }
                xml += "<w:lvlText w:val=\"\(text)\"/><w:lvlJc w:val=\"left\"/>"
                xml +=
                    "<w:pPr><w:ind w:left=\"\(DocxWriter.levelIndent * (level + 1))\" w:hanging=\"\(DocxWriter.hanging)\"/></w:pPr>"
                if kind == 0 {
                    xml += "<w:rPr><w:rFonts w:ascii=\"Calibri\" w:hAnsi=\"Calibri\" w:hint=\"default\"/></w:rPr>"
                }
                xml += "</w:lvl>"
            }
            return xml + "</w:abstractNum>"
        }
        var xml = DocxWriter.header + "<w:numbering \(DocxWriter.namespaces)>"
        xml += abstract(0, 0) + abstract(1, 1) + abstract(2, 2)
        for (index, instance) in numberings.enumerated() {
            xml += "<w:num w:numId=\"\(index + 1)\"><w:abstractNumId w:val=\"\(instance.kind)\"/>"
            // always: lists share an abstract numbering, and Word goes on counting through it
            xml += "<w:lvlOverride w:ilvl=\"\(instance.level)\">"
            xml += "<w:startOverride w:val=\"\(instance.start)\"/></w:lvlOverride>"
            xml += "</w:num>"
        }
        return xml + "</w:numbering>"
    }

    // MARK: package parts

    func contentTypes() -> String {
        var xml =
            DocxWriter.header
            + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">"
            + "<Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/>"
            + "<Default Extension=\"xml\" ContentType=\"application/xml\"/>"
        for format in usedFormats.sorted(by: { $0.rawValue < $1.rawValue }) {
            let type = format == .jpeg ? "image/jpeg" : "image/\(format.rawValue)"
            xml += "<Default Extension=\"\(format.fileExtension)\" ContentType=\"\(type)\"/>"
        }
        let wordprocessing = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        xml +=
            "<Override PartName=\"/word/document.xml\" ContentType=\"\(wordprocessing).document.main+xml\"/>"
            + "<Override PartName=\"/word/styles.xml\" ContentType=\"\(wordprocessing).styles+xml\"/>"
            + "<Override PartName=\"/word/numbering.xml\" ContentType=\"\(wordprocessing).numbering+xml\"/>"
            + "<Override PartName=\"/word/settings.xml\" ContentType=\"\(wordprocessing).settings+xml\"/>"
            + "<Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>"
            + "<Override PartName=\"/docProps/app.xml\" "
            + "ContentType=\"application/vnd.openxmlformats-officedocument.extended-properties+xml\"/>"
            + "</Types>"
        return xml
    }

    func relationships() -> String {
        let base = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        var xml =
            DocxWriter.header + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">"
            + "<Relationship Id=\"rId1\" Type=\"\(base)/styles\" Target=\"styles.xml\"/>"
            + "<Relationship Id=\"rId2\" Type=\"\(base)/numbering\" Target=\"numbering.xml\"/>"
            + "<Relationship Id=\"rId3\" Type=\"\(base)/settings\" Target=\"settings.xml\"/>"
        for image in imageRelationships {
            xml += "<Relationship Id=\"\(image.id)\" Type=\"\(base)/image\" Target=\"\(image.target)\"/>"
        }
        for link in hyperlinkOrder {
            xml +=
                "<Relationship Id=\"\(link.id)\" Type=\"\(base)/hyperlink\" "
                + "Target=\"\(DocxXML.escape(link.url))\" TargetMode=\"External\"/>"
        }
        return xml + "</Relationships>"
    }

    // MARK: colors

    /// The bar of a callout, by the color of the palette of the preview.
    static func calloutBar(_ color: String) -> String {
        switch color {
        case "gray": return "6B7280"
        case "green": return "16A34A"
        case "yellow": return "CA8A04"
        case "orange": return "EA580C"
        case "red": return "DC2626"
        case "purple": return "9333EA"
        default: return "2563EB"
        }
    }

    /// The pale background of a callout: the color of its bar, mostly white.
    static func calloutTint(_ color: String) -> String {
        let hex = calloutBar(color)
        let value = Int(hex, radix: 16) ?? 0
        let parts = [(value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF]
        return parts.map { String(format: "%02X", ($0 * 10 + 255 * 90) / 100) }.joined()
    }

    // MARK: pictures

    /// The size of a picture in the document, in EMU: what the page said (CSS pixels, at 96 dpi), the proportions
    /// of the picture where one side is missing, and never more than the text width or a page high. Whatever the
    /// numbers are (infinite, not a number, enormous), the result is a finite size within the page.
    static func pictureExtent(_ picture: DocxPicture, _ image: DocxImage, width available: Int) -> (cx: Int, cy: Int) {
        func side(_ value: Double?) -> Double {
            guard let value, value.isFinite, value > 0 else { return 0 }
            return min(value, 100_000)
        }
        let ratio = Double(image.pixelHeight) / Double(max(1, image.pixelWidth))
        var width = side(picture.width)
        var height = side(picture.height)
        switch (width > 0, height > 0) {
        case (true, true): break
        case (true, false): height = width * ratio
        case (false, true): width = height / max(ratio, 1e-9)
        case (false, false):
            width = Double(image.pixelWidth)
            height = Double(image.pixelHeight)
        }
        let maxWidth = Double(max(600, available)) / DocxWriter.twipsPerPixel
        let scale = min(1, maxWidth / max(width, 1e-9), 900 / max(height, 1e-9))
        func emu(_ pixels: Double) -> Int {
            let value = (pixels * scale * DocxWriter.emuPerPixel).rounded()
            return value.isFinite ? max(1, Int(min(value, 1e10))) : 1
        }
        return (emu(width), emu(height))
    }
}

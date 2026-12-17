import Foundation

/// `word/styles.xml`: the styles the note uses, under the names Word knows (so that the outline, the navigation
/// pane and a table of contents work, and the user can restyle the whole document in one place).
enum DocxStyles {
    /// Heading size (half points), the space above and below (twentieths of a point).
    private struct HeadingLook {
        var size: Int
        var before: Int
        var after: Int
    }

    private static let headings = [
        HeadingLook(size: 36, before: 360, after: 120), HeadingLook(size: 30, before: 280, after: 100),
        HeadingLook(size: 26, before: 240, after: 80), HeadingLook(size: 24, before: 200, after: 60),
        HeadingLook(size: 22, before: 160, after: 60), HeadingLook(size: 22, before: 160, after: 60),
    ]

    static let monospace = "Consolas"

    static func xml(language: String) -> String {
        let lang = language.isEmpty ? "" : "<w:lang w:val=\"\(DocxXML.escape(language))\"/>"
        var styles = """
            <w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Calibri" \
            w:cs="Calibri"/><w:sz w:val="22"/><w:szCs w:val="22"/>\(lang)</w:rPr></w:rPrDefault>\
            <w:pPrDefault><w:pPr><w:spacing w:after="120" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault>\
            </w:docDefaults>
            <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>
            <w:style w:type="character" w:default="1" w:styleId="DefaultParagraphFont">\
            <w:name w:val="Default Paragraph Font"/><w:uiPriority w:val="1"/><w:semiHidden/><w:unhideWhenUsed/></w:style>
            <w:style w:type="table" w:default="1" w:styleId="TableNormal"><w:name w:val="Normal Table"/>\
            <w:uiPriority w:val="99"/><w:semiHidden/><w:unhideWhenUsed/><w:tblPr><w:tblInd w:w="0" w:type="dxa"/>\
            <w:tblCellMar><w:top w:w="0" w:type="dxa"/><w:left w:w="108" w:type="dxa"/><w:bottom w:w="0" w:type="dxa"/>\
            <w:right w:w="108" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style>
            <w:style w:type="numbering" w:default="1" w:styleId="NoList"><w:name w:val="No List"/>\
            <w:uiPriority w:val="99"/><w:semiHidden/><w:unhideWhenUsed/></w:style>
            """
        for (index, heading) in headings.enumerated() {
            let level = index + 1
            let color = level == 1 ? "1F2328" : "24292F"
            styles += """

                <w:style w:type="paragraph" w:styleId="Heading\(level)"><w:name w:val="heading \(level)"/>\
                <w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:uiPriority w:val="9"/><w:qFormat/>\
                <w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="\(heading.before)" w:after="\(heading.after)"/>\
                <w:outlineLvl w:val="\(index)"/></w:pPr>\
                <w:rPr><w:b/><w:bCs/><w:color w:val="\(color)"/><w:sz w:val="\(heading.size)"/>\
                <w:szCs w:val="\(heading.size)"/></w:rPr></w:style>
                """
        }
        styles += """

            <w:style w:type="paragraph" w:styleId="Quote"><w:name w:val="Quote"/><w:basedOn w:val="Normal"/>\
            <w:next w:val="Normal"/><w:uiPriority w:val="29"/><w:qFormat/>\
            <w:pPr><w:pBdr><w:left w:val="single" w:sz="18" w:space="8" w:color="AEB4BB"/></w:pBdr></w:pPr>\
            <w:rPr><w:i/><w:iCs/><w:color w:val="57606A"/></w:rPr></w:style>
            <w:style w:type="paragraph" w:customStyle="1" w:styleId="Callout"><w:name w:val="Callout"/>\
            <w:basedOn w:val="Normal"/><w:qFormat/>\
            <w:pPr><w:pBdr><w:left w:val="single" w:sz="24" w:space="8" w:color="2563EB"/></w:pBdr>\
            <w:shd w:val="clear" w:color="auto" w:fill="EEF3FD"/><w:spacing w:after="0"/></w:pPr></w:style>
            <w:style w:type="paragraph" w:customStyle="1" w:styleId="Code"><w:name w:val="Code"/>\
            <w:basedOn w:val="Normal"/><w:qFormat/>\
            <w:pPr><w:pBdr><w:top w:val="single" w:sz="4" w:space="4" w:color="D0D7DE"/>\
            <w:left w:val="single" w:sz="4" w:space="4" w:color="D0D7DE"/>\
            <w:bottom w:val="single" w:sz="4" w:space="4" w:color="D0D7DE"/>\
            <w:right w:val="single" w:sz="4" w:space="4" w:color="D0D7DE"/></w:pBdr>\
            <w:shd w:val="clear" w:color="auto" w:fill="F6F8FA"/><w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr>\
            <w:rPr><w:rFonts w:ascii="\(monospace)" w:hAnsi="\(monospace)" w:cs="\(monospace)"/><w:sz w:val="19"/>\
            <w:szCs w:val="19"/></w:rPr></w:style>
            <w:style w:type="character" w:customStyle="1" w:styleId="InlineCode"><w:name w:val="Inline Code"/>\
            <w:basedOn w:val="DefaultParagraphFont"/><w:uiPriority w:val="1"/><w:qFormat/>\
            <w:rPr><w:rFonts w:ascii="\(monospace)" w:hAnsi="\(monospace)" w:cs="\(monospace)"/><w:sz w:val="20"/>\
            <w:szCs w:val="20"/><w:shd w:val="clear" w:color="auto" w:fill="EFF1F3"/></w:rPr></w:style>
            <w:style w:type="character" w:styleId="Hyperlink"><w:name w:val="Hyperlink"/>\
            <w:basedOn w:val="DefaultParagraphFont"/><w:uiPriority w:val="99"/><w:unhideWhenUsed/>\
            <w:rPr><w:color w:val="0563C1"/><w:u w:val="single"/></w:rPr></w:style>
            <w:style w:type="table" w:styleId="TableGrid"><w:name w:val="Table Grid"/><w:basedOn w:val="TableNormal"/>\
            <w:uiPriority w:val="39"/><w:pPr><w:spacing w:after="0" w:line="240" w:lineRule="auto"/></w:pPr>\
            <w:tblPr><w:tblBorders><w:top w:val="single" w:sz="4" w:space="0" w:color="BFC5CC"/>\
            <w:left w:val="single" w:sz="4" w:space="0" w:color="BFC5CC"/>\
            <w:bottom w:val="single" w:sz="4" w:space="0" w:color="BFC5CC"/>\
            <w:right w:val="single" w:sz="4" w:space="0" w:color="BFC5CC"/>\
            <w:insideH w:val="single" w:sz="4" w:space="0" w:color="BFC5CC"/>\
            <w:insideV w:val="single" w:sz="4" w:space="0" w:color="BFC5CC"/></w:tblBorders>\
            <w:tblCellMar><w:top w:w="40" w:type="dxa"/><w:left w:w="108" w:type="dxa"/>\
            <w:bottom w:w="40" w:type="dxa"/><w:right w:w="108" w:type="dxa"/></w:tblCellMar></w:tblPr></w:style>
            """
        return DocxWriter.header
            + "<w:styles xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\">\(styles)</w:styles>"
    }
}

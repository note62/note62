import VaultKit

extension OpenNote {
    /// A CSV file (docs/22): plain text that is drawn as one table.
    public var isCSV: Bool { CSVFile.isCSV(path) }

    /// Plain text that is not Markdown: a diagram source or a CSV file.
    public var isPlainText: Bool { diagram != nil || isCSV }

    /// What the preview shows: a note as it is; a diagram source as the block of code, a CSV file as the table that
    /// draws it in a note, so the same renderer is used.
    public var previewSource: String {
        isCSV ? CSVFile.previewMarkdown(for: text) : diagram?.previewMarkdown(for: text) ?? text
    }

    /// The line of the file that a line of the preview comes from: the table of a CSV file has one line per record,
    /// not per line of the file; the preview of a note and of a diagram file is read line by line.
    func sourceLine(ofPreviewLine line: Int) -> Int {
        isCSV ? CSVFile.sourceLine(ofPreviewLine: line, in: text) : line
    }
}

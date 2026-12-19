import VaultKit

extension OpenNote {
    /// A CSV file (docs/22): plain text that is drawn as one table.
    public var isCSV: Bool { CSVFile.isCSV(path) }

    /// A JSON or YAML file (#832): plain text that is edited as code and shown as a block of code.
    public var dataFile: DataFile? { DataFile(fileName: path) }

    /// Plain text that is not Markdown: a diagram source, a CSV file or a data file.
    public var isPlainText: Bool { diagram != nil || isCSV || dataFile != nil }

    /// What the preview shows: a note as it is; a diagram source as the block of code, a CSV file as the table that
    /// draws it in a note, so the same renderer is used.
    public var previewSource: String {
        if isCSV { return CSVFile.previewMarkdown(for: text) }
        if let dataFile { return dataFile.previewMarkdown(for: text) }
        return diagram?.previewMarkdown(for: text) ?? text
    }

    /// The line of the file that a line of the preview comes from: the table of a CSV file has one line per record,
    /// not per line of the file; the preview of a note and of a diagram file is read line by line.
    func sourceLine(ofPreviewLine line: Int) -> Int {
        isCSV ? CSVFile.sourceLine(ofPreviewLine: line, in: text) : line
    }
}

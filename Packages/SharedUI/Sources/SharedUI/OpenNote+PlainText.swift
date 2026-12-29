import EditorKit
import MarkdownKit
import VaultKit

extension EditorConfiguration {
    /// The configuration for the editor of `note`: a file of source text is edited as plain text, with the colors of
    /// its language and without the menu of the note.
    @MainActor
    public func editing(_ note: OpenNote) -> EditorConfiguration {
        var result = self
        result.isPlainText = note.isPlainText
        result.diagramLanguage = note.diagram.flatMap { DiagramLanguage(info: $0.fenceLanguage) }
        result.isCSV = note.isCSV
        result.codeLanguage = note.dataFile.flatMap { CodeFileLanguage(info: $0.fenceLanguage) }
        if note.isPlainText { result.contextMenu = nil }
        return result
    }
}

extension OpenNote {
    /// The language of the file when it is a diagram source (docs/03): plain text that is drawn as one diagram.
    public var diagram: DiagramFile? { DiagramFile(fileName: DiagramEmbeds.shownPath(path)) }

    /// A CSV file (docs/22): plain text that is drawn as one table.
    public var isCSV: Bool { CSVFile.isCSV(DiagramEmbeds.shownPath(path)) }

    /// A JSON or YAML file (#832): plain text that is edited as code and shown as a block of code.
    public var dataFile: DataFile? { DataFile(fileName: DiagramEmbeds.shownPath(path)) }

    /// Plain text that is not Markdown: a diagram source, a CSV file or a data file.
    public var isPlainText: Bool { diagram != nil || isCSV || dataFile != nil }

    /// What the preview shows: a note as it is; a diagram source as the block of code, a CSV file as the table that
    /// draws it in a note, so the same renderer is used.
    public var previewSource: String {
        if isCSV { return CSVFile.previewMarkdown(for: text) }
        if let dataFile { return DataPreview.markdown(for: text, language: dataFile) }
        return diagram?.previewMarkdown(for: text) ?? text
    }

    /// Whether "Format JSON" applies: the open file is a JSON file.
    public var canFormatJSON: Bool { dataFile == .json }

    /// Format JSON (#832): rewrites the text of a JSON file with an indent of two spaces, the order of keys and the
    /// text of values as they were. One step of undo. A text that is not valid JSON stays as it is.
    /// - Returns: `nil` when the file was formatted (or was formatted already), otherwise the error to show.
    @discardableResult
    public func formatJSON() -> DataSyntaxError? {
        guard canFormatJSON else { return nil }
        do {
            let formatted = try JSONFormat.format(editor.text)
            editor.applyAppTextChange(to: formatted)
            return nil
        } catch let error as DataSyntaxError {
            return error
        } catch {
            return DataSyntaxError(line: 1, reason: .parser(error.localizedDescription))
        }
    }

    /// The line of the file that a line of the preview comes from: the table of a CSV file has one line per record,
    /// not per line of the file; the strip of an error in front of the source of a data file shifts its lines (the tree of a
    /// data file carries the lines of the file itself); the preview of a note and of a diagram file is read line by line.
    /// Where the preview has to be scrolled to show the line of the editor (and back): the strip of an error in front of
    /// the source of a data file shifts the lines of the preview (#832).
    func previewScrollLine(ofSourceLine line: Double) -> Double { line + Double(previewLineOffset) }

    func sourceScrollLine(ofPreviewLine line: Double) -> Double { max(line - Double(previewLineOffset), 0) }

    private var previewLineOffset: Int { dataFile.map { DataPreview.lineOffset(for: text, language: $0) } ?? 0 }

    func sourceLine(ofPreviewLine line: Int) -> Int {
        if let dataFile { return max(line - DataPreview.lineOffset(for: text, language: dataFile), 0) }
        return isCSV ? CSVFile.sourceLine(ofPreviewLine: line, in: text) : line
    }
}

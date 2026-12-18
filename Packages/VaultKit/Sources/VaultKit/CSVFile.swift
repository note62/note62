import Foundation

/// A CSV file in the vault (docs/22). For the vault, the index and synchronization it is an attachment, but it opens
/// in the editor as plain text, and the preview draws it as one table. Nothing is indexed from it.
public enum CSVFile {
    /// Whether `fileName` (or a path) is a CSV file: the extension `.csv` in any case, with a name before it.
    public static func isCSV(_ fileName: String) -> Bool {
        let name = (fileName as NSString).lastPathComponent
        let stem = (name as NSString).deletingPathExtension
        return (name as NSString).pathExtension.lowercased() == "csv" && !stem.isEmpty
    }

    /// The suffix of the path under which the preview knows a CSV file that a note embeds (`![[data.csv]]`,
    /// `![](data.csv)`). As for a diagram file (``DiagramFile``), the page renders an embed whose path ends with `.md`
    /// as a note, so the host hands it the file as the text of a note at this path (the table of
    /// ``previewMarkdown(for:)``) and maps the path back when a click opens the file.
    public static let embedSuffix = ".n62csv.md"

    /// The path the page gets for the CSV file at `path` (see ``embedSuffix``).
    public static func embedPath(for path: String) -> String { path + embedSuffix }

    /// The path of the CSV file for a path of the page, `nil` when it is not an ``embedPath(for:)``.
    public static func filePath(fromEmbedPath path: String) -> String? {
        guard path.hasSuffix(embedSuffix), path.count > embedSuffix.count else { return nil }
        return String(path.dropLast(embedSuffix.count))
    }

    /// The delimiters that are recognized, in the order that decides a tie.
    static let delimiters: [Character] = [",", ";", "\t"]

    /// The delimiter of `text`: the one that occurs most in the first record outside quotes (`,` when none does).
    /// Empty lines before the first record do not count.
    public static func delimiter(of text: String) -> Character {
        var counts: [Character: Int] = [:]
        var inQuotes = false
        var started = false
        for character in text {
            if character == "\"" {
                inQuotes.toggle()
                started = true
            } else if !inQuotes {
                if character.isNewline {
                    if started { break }
                    continue
                }
                started = true
                if delimiters.contains(character) { counts[character, default: 0] += 1 }
            }
        }
        var best: Character = ","
        var most = 0
        for candidate in delimiters where counts[candidate, default: 0] > most {
            best = candidate
            most = counts[candidate, default: 0]
        }
        return best
    }

    /// The records of `text` (RFC 4180): quoted values may hold the delimiter, line breaks and `""` for a quote.
    /// A leading byte order mark is skipped, an empty line is not a record. Every record has as many values as the
    /// first one (the header): a shorter record is padded with empty values, extra values are dropped. An empty text
    /// has no records.
    public static func parse(_ text: String) -> [[String]] { scan(text).records }

    /// The 0-based line of the file on which each record of ``parse(_:)`` starts (a value in quotes may span lines).
    public static func recordLines(of text: String) -> [Int] { scan(text).lines }

    /// The instructions at the start of a file (docs/22 "Pokyny v souboru CSV"): present only when the first line is
    /// `# table` (optionally with `decimal: ,`). Every line that starts with `#` up to the first one that does not
    /// is an instruction line (without the `# `); that one is the header.
    public struct Instructions: Equatable {
        /// Whether the first line declares `decimal: ,`.
        public var decimalComma: Bool
        /// The column lines, as in the comment of a note (`-` skips a column).
        public var lines: [String]
        /// The number of lines of the file that the instructions take.
        public var lineCount: Int
        /// The file after the instructions.
        public var rest: String

        /// The lines the instructions take in the preview text: the comment of a note above the table.
        public var previewLineCount: Int { 2 + max(1, lines.count) }

        /// The comment of a note that holds the instructions (`<!-- table … -->`, a line for every instruction).
        public var comment: String {
            let header = "<!-- table" + (decimalComma ? " decimal: ," : "")
            let body = lines.isEmpty ? [""] : lines.map { $0.replacingOccurrences(of: "-->", with: "-- >") }
            return ([header] + body + ["-->"]).joined(separator: "\n") + "\n"
        }
    }

    /// The instructions of `text`, `nil` when the file has none (its first line is not `# table`).
    public static func instructions(of text: String) -> Instructions? {
        let source = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        var lines: [String] = []
        var first: String?
        var index = source.startIndex
        var count = 0
        while index < source.endIndex {
            var end = index
            while end < source.endIndex, !source[end].isNewline { end = source.index(after: end) }
            let line = source[index..<end]
            guard line.hasPrefix("#") else { break }
            let content = String(line.dropFirst().drop { $0 == " " }).trimmingCharacters(in: .whitespaces)
            if first == nil {
                // The whole marker: `table`, optionally `decimal: ,` (a header such as `# table name,Price` is data).
                let marker = #"^table(\s+decimal:\s*,)?$"#
                guard content.range(of: marker, options: [.regularExpression, .caseInsensitive]) != nil else {
                    return nil
                }
                first = content
            } else {
                lines.append(content)
            }
            count += 1
            index = end < source.endIndex ? source.index(after: end) : end
        }
        guard let first else { return nil }
        let comma = first.lowercased().contains("decimal")
        return Instructions(decimalComma: comma, lines: lines, lineCount: count, rest: String(source[index...]))
    }

    private static func scan(_ text: String) -> (records: [[String]], lines: [Int]) {
        let found = instructions(of: text)
        let source = found?.rest ?? (text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
        let offset = found?.lineCount ?? 0
        let separator = delimiter(of: source).unicodeScalars.first
        var records: [[String]] = []
        var lines: [Int] = []
        var line = offset
        var recordLine = offset
        var record: [String] = []
        var value = ""
        var inQuotes = false
        var valueStarted = false
        // Unicode scalars, not characters: "\r\n" is one Character, and a quote may follow a delimiter directly.
        let scalars = Array(source.unicodeScalars)
        var index = 0
        func endValue() {
            record.append(value)
            value = ""
            valueStarted = false
        }
        func endRecord() {
            let empty = record.isEmpty && value.isEmpty && !valueStarted
            endValue()
            if !empty {
                records.append(record)
                lines.append(recordLine)
            }
            record = []
        }
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            if inQuotes {
                if scalar == "\"" {
                    if index < scalars.count, scalars[index] == "\"" {
                        value.unicodeScalars.append("\"")
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    if scalar == "\n" || (scalar == "\r" && !(index < scalars.count && scalars[index] == "\n")) {
                        line += 1
                    }
                    value.unicodeScalars.append(scalar)
                }
            } else if scalar == "\"" && !valueStarted {
                inQuotes = true
                valueStarted = true
            } else if scalar == "\n" {
                endRecord()
                line += 1
                recordLine = line
            } else if scalar == "\r" {
                if index < scalars.count, scalars[index] == "\n" { index += 1 }
                endRecord()
                line += 1
                recordLine = line
            } else if scalar == separator {
                endValue()
                valueStarted = false
            } else {
                value.unicodeScalars.append(scalar)
                valueStarted = true
            }
        }
        // The last record has no line break; a text that ends with one has no empty record after it.
        if valueStarted || !value.isEmpty || !record.isEmpty { endRecord() }
        guard let width = records.first?.count else { return ([], []) }
        let padded = records.map { row in
            row.count >= width ? Array(row.prefix(width)) : row + Array(repeating: "", count: width - row.count)
        }
        return (padded, lines)
    }

    /// The line of the file that a line of the table of ``previewMarkdown(for:)`` comes from: the header and the line
    /// under it are the first record, every other line is one record. Past the last record: its line.
    public static func sourceLine(ofPreviewLine previewLine: Int, in text: String) -> Int {
        let lines = recordLines(of: text)
        guard !lines.isEmpty else { return previewLine }
        let previewLine = previewLine - (instructions(of: text)?.previewLineCount ?? 0)
        let record = previewLine <= 1 ? 0 : previewLine - 1
        return lines[min(max(record, 0), lines.count - 1)]
    }

    /// The text that makes the preview draw `source` as one table: a Markdown table (under the comment with the instructions of the file, if it has any) with the first record as its
    /// header, the same table that a note holds, so the same renderer is used. The values are text, never Markdown:
    /// every ASCII punctuation character is escaped and a line break inside a value becomes `<br>`. Empty for a file
    /// without a record.
    public static func previewMarkdown(for source: String) -> String {
        let records = parse(source)
        guard let header = records.first, !header.isEmpty else { return "" }
        func line(_ values: [String]) -> String { "| " + values.map(cell).joined(separator: " | ") + " |\n" }
        var markdown = (instructions(of: source)?.comment ?? "") + line(header)
        markdown += "|" + String(repeating: " --- |", count: header.count) + "\n"
        for row in records.dropFirst() { markdown += line(row) }
        return markdown
    }

    /// A value as the content of a table cell.
    static func cell(_ value: String) -> String {
        var result = ""
        for character in value {
            if character.isNewline {
                result += "<br>"
            } else {
                if character.isASCII, character.isPunctuation || character.isSymbol { result.append("\\") }
                result.append(character)
            }
        }
        return result
    }
}

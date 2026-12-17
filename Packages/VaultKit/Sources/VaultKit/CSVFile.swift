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

    /// The delimiters that are recognized, in the order that decides a tie.
    static let delimiters: [Character] = [",", ";", "\t"]

    /// The delimiter of `text`: the one that occurs most in the first record outside quotes (`,` when none does).
    public static func delimiter(of text: String) -> Character {
        var counts: [Character: Int] = [:]
        var inQuotes = false
        for character in text {
            if character == "\"" {
                inQuotes.toggle()
            } else if !inQuotes {
                if character.isNewline { break }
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
    public static func parse(_ text: String) -> [[String]] {
        let source = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let separator = delimiter(of: source).unicodeScalars.first
        var records: [[String]] = []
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
            if !empty { records.append(record) }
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
                    value.unicodeScalars.append(scalar)
                }
            } else if scalar == "\"" && !valueStarted {
                inQuotes = true
                valueStarted = true
            } else if scalar == "\n" {
                endRecord()
            } else if scalar == "\r" {
                if index < scalars.count, scalars[index] == "\n" { index += 1 }
                endRecord()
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
        guard let width = records.first?.count else { return [] }
        return records.map { row in
            row.count >= width ? Array(row.prefix(width)) : row + Array(repeating: "", count: width - row.count)
        }
    }

    /// The text that makes the preview draw `source` as one table: a Markdown table with the first record as its
    /// header, the same table that a note holds, so the same renderer is used. The values are text, never Markdown:
    /// every ASCII punctuation character is escaped and a line break inside a value becomes `<br>`. Empty for a file
    /// without a record.
    public static func previewMarkdown(for source: String) -> String {
        let records = parse(source)
        guard let header = records.first, !header.isEmpty else { return "" }
        func line(_ values: [String]) -> String { "| " + values.map(cell).joined(separator: " | ") + " |\n" }
        var markdown = line(header)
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

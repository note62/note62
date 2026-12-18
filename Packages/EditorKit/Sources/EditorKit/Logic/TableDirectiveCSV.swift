import Foundation

/// The directive lines at the start of a CSV file (docs/22, "Pokyny v souboru CSV"): `# table`, then a line
/// `# …` for every column, up to the header. Found only when the first line is `# table`.
extension TableDirectiveBlock {
    /// The block of the file, `nil` when it has no directives. The ranges of the lines start behind `# `, so the
    /// rules of ``TableDirectiveLine`` apply to them as to the lines of a comment.
    public static func csv(in text: NSString) -> TableDirectiveBlock? {
        guard text.length > 0 else { return nil }
        var offset = text.character(at: 0) == 0xFEFF ? 1 : 0
        var directives: [NSRange] = []
        var isFirst = true
        var end = offset
        while offset < text.length {
            let line = text.lineParts(at: offset)
            // The byte order mark is not part of the first line.
            let first = line.content.location == 0 ? offset : line.content.location
            guard first < NSMaxRange(line.content), text.character(at: first) == 0x23 else { break }
            var start = first + 1
            let limit = NSMaxRange(line.content)
            while start < limit, text.character(at: start) == 0x20 { start += 1 }
            let range = NSRange(location: start, length: limit - start)
            if isFirst {
                let marker = text.substring(with: range).trimmingCharacters(in: .whitespaces)
                let pattern = #"^table(\s+decimal:\s*,)?$"#
                guard marker.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil else {
                    return nil
                }
                isFirst = false
            } else {
                directives.append(range)
            }
            end = limit
            offset = NSMaxRange(line.full)
        }
        guard !isFirst else { return nil }
        let names = headerNames(in: text, from: offset)
        let lines = directives.enumerated().map { index, range in
            Line(range: range, hint: names.map { hint(index, $0) } ?? .none)
        }
        return TableDirectiveBlock(lines: lines, isActive: true, range: NSRange(location: 0, length: end))
    }

    private static func hint(_ index: Int, _ names: [String]) -> Hint {
        index < names.count ? .column(names[index]) : .missing
    }

    /// The values of the first record from `offset` (empty lines are skipped), `nil` when there is none.
    private static func headerNames(in text: NSString, from offset: Int) -> [String]? {
        var position = offset
        while position < text.length, text.lineParts(at: position).content.length == 0 {
            position = NSMaxRange(text.lineParts(at: position).full)
        }
        guard position < text.length else { return nil }
        // The record may span lines (a value in quotes); a bigger one is not read.
        let limit = min(text.length, position + 10_000)
        var units: [unichar] = []
        var inQuotes = false
        var index = position
        while index < limit {
            let unit = text.character(at: index)
            if unit == 0x22 { inQuotes.toggle() }
            if !inQuotes, unit == 0x0A || unit == 0x0D { break }
            units.append(unit)
            index += 1
        }
        let record = Array(String(decoding: units, as: UTF16.self))
        let separator = delimiter(of: record)
        var values: [String] = []
        var value = ""
        var quoted = false
        var cursor = 0
        while cursor < record.count {
            let character = record[cursor]
            if quoted {
                if character == "\"" {
                    if cursor + 1 < record.count, record[cursor + 1] == "\"" {
                        value.append("\"")
                        cursor += 1
                    } else {
                        quoted = false
                    }
                } else {
                    value.append(character)
                }
            } else if character == "\"" {
                quoted = true
            } else if character == separator {
                values.append(value)
                value = ""
            } else {
                value.append(character)
            }
            cursor += 1
        }
        values.append(value)
        return values
    }

    /// The delimiter that occurs most outside quotes (`,` when none does), as `VaultKit.CSVFile` reads it.
    private static func delimiter(of record: [Character]) -> Character {
        var counts: [Character: Int] = [:]
        var inQuotes = false
        for character in record {
            if character == "\"" {
                inQuotes.toggle()
            } else if !inQuotes, [",", ";", "\t"].contains(character) {
                counts[character, default: 0] += 1
            }
        }
        var best: Character = ","
        var most = 0
        for candidate in [Character(","), ";", "\t"] where counts[candidate, default: 0] > most {
            best = candidate
            most = counts[candidate, default: 0]
        }
        return best
    }
}

/// The suggestions on a directive line: types, `sort`, summaries and `width` (docs/22, "Editor").
public enum TableDirectiveCompletion {
    /// The directive line (its text range) that holds `offset`: a line of the comment above a table, or of the
    /// `#` lines of a CSV file when `isCSV`.
    static func line(in text: NSString, at offset: Int, isCSV: Bool) -> NSRange? {
        let block =
            isCSV
            ? TableDirectiveBlock.csv(in: text)
            : TableDirectiveBlock.blocks(in: text, overlapping: NSRange(location: offset, length: 0)).first
        guard let block, block.isActive else { return nil }
        return block.lines.first { $0.range.location <= offset && offset <= NSMaxRange($0.range) }?.range
    }

    /// The completion the caret is in, `nil` when it is not in an item of a directive line or nothing is typed.
    public static func context(in text: NSString, caret: Int, isCSV: Bool) -> LinkCompletionContext? {
        guard caret > 0, caret <= text.length, let line = line(in: text, at: caret, isCSV: isCSV) else { return nil }
        let content = text.substring(with: line)
        let offset = caret - line.location
        guard
            let current = TableDirectiveLine.items(of: content).first(where: {
                $0.range.location < offset && offset <= NSMaxRange($0.range)
            })
        else { return nil }
        let query = (content as NSString).substring(
            with: NSRange(location: current.range.location, length: offset - current.range.location))
        return LinkCompletionContext(
            stage: .tableDirective, isEmbed: false, query: query,
            range: NSRange(location: line.location + current.range.location, length: current.range.length),
            trailing: .open)
    }

    /// The items that start with `query` and are not used up on the line the context is in; the item that is
    /// typed does not count as used.
    public static func suggestions(
        in text: NSString, context: LinkCompletionContext, isCSV: Bool
    ) -> [LinkSuggestion] {
        guard let line = line(in: text, at: context.range.location, isCSV: isCSV) else { return [] }
        let item = NSRange(location: context.range.location - line.location, length: context.range.length)
        let rest = (text.substring(with: line) as NSString).replacingCharacters(in: item, with: "")
        let usage = TableDirectiveLine.usage(of: rest)
        var candidates: [String] = []
        if !usage.kinds.contains(.type) {
            candidates += ["date", "bool", "number", "number(2)", "percent", "money(CZK)"]
        }
        if !usage.kinds.contains(.sort) { candidates += ["sort 1", "sort 1:asc", "sort 1:desc"] }
        if !usage.kinds.contains(.summary) {
            candidates += ["sum", "avg", "count", "min", "max"].filter {
                TableDirectiveLine.summaryUsable($0, type: usage.type)
            }
        }
        if !usage.kinds.contains(.width) { candidates.append("width(120)") }
        let typed = context.query.lowercased()
        return candidates.filter { $0.hasPrefix(typed) && $0 != typed }.prefix(TokenCompletion.limit).map {
            LinkSuggestion(kind: .tableDirective, title: $0)
        }
    }
}

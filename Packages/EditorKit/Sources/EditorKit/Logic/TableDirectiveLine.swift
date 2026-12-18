import Foundation

/// Why an item of a directive line of a table is not used (docs/22, "Editor"). The preview skips such an item
/// silently; the editor marks it.
public enum TableDirectiveProblem: Equatable, Sendable {
    /// Not an item of the language (`bold`, `sorted`).
    case unknown
    /// A known item with a wrong argument (`money(KČ)`, `width(0)`, `number(x)`).
    case invalidArgument
    /// The kind of the item (type, `sort`, summary, `width`) was given before, the first one counts.
    case duplicate
    /// A summary that means nothing for the type of the column (`sum` of a date, `avg` of text).
    case unusable
}

/// One item of a directive line: the part between commas, trimmed.
public struct TableDirectiveItem: Equatable, Sendable {
    /// UTF-16 offsets inside the line.
    public var range: NSRange
    public var problem: TableDirectiveProblem?
}

/// The rules of one directive line, the same as those of the preview (`Web/src/plugins/tablewidths.js`,
/// `tabletypes.js` and `tablecalc.js`): items are split at commas outside parentheses; of every kind of item the
/// first valid one counts; an item that is not valid is skipped. A pure function, so the editor and the page agree.
public enum TableDirectiveLine {
    /// The items of `line` (empty parts and `-`, which means "no directives", are left out).
    public static func items(of line: String) -> [(range: NSRange, text: String)] {
        let text = line as NSString
        var result: [(range: NSRange, text: String)] = []
        var depth = 0
        var from = 0
        func flush(_ to: Int) {
            var lo = from
            var hi = to
            while lo < hi, isSpace(text.character(at: lo)) { lo += 1 }
            while hi > lo, isSpace(text.character(at: hi - 1)) { hi -= 1 }
            let range = NSRange(location: lo, length: hi - lo)
            let item = text.substring(with: range)
            if !item.isEmpty, item != "-" { result.append((range, item)) }
        }
        for index in 0..<text.length {
            let unit = text.character(at: index)
            if unit == 0x28 {
                depth += 1
            } else if unit == 0x29, depth > 0 {
                depth -= 1
            } else if unit == 0x2C, depth == 0 {
                flush(index)
                from = index + 1
            }
        }
        flush(text.length)
        return result
    }

    private static func isSpace(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x09 }

    enum Kind: Hashable { case type, sort, summary, width }

    private enum Reading {
        case valid(Kind, type: String?)
        case invalid
        case unknown
    }

    private static func matches(_ pattern: String, _ item: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let text = item as NSString
        guard let match = regex.firstMatch(in: item, range: NSRange(location: 0, length: text.length)) else {
            return nil
        }
        return (1..<match.numberOfRanges).map {
            let range = match.range(at: $0)
            return range.location == NSNotFound ? "" : text.substring(with: range)
        }
    }

    private static func isDigits(_ text: String) -> Bool { matches(#"^(\d{1,2})$"#, text) != nil }

    private static func read(_ item: String) -> Reading {
        if let width = matches(#"^width\(\s*(\d+(?:\.\d+)?)\s*\)$"#, item) {
            return (Double(width[0]) ?? 0) > 0 ? .valid(.width, type: nil) : .invalid
        }
        if matches(#"^sort\s+(\d{1,4})(?:\s*:\s*(?:asc|desc))?$"#, item) != nil { return .valid(.sort, type: nil) }
        if matches(#"^(sum|avg|count|min|max)$"#, item) != nil { return .valid(.summary, type: nil) }
        guard let shape = matches(#"^([a-z]+)(?:\(([^()]*)\))?$"#, item) else { return .unknown }
        let name = shape[0].lowercased()
        let hasArguments = item.contains("(")
        let arguments =
            hasArguments
            ? shape[1].split(separator: ",", omittingEmptySubsequences: false).map {
                $0.trimmingCharacters(in: .whitespaces)
            } : []
        switch name {
        case "date", "bool":
            return hasArguments ? .invalid : .valid(.type, type: name)
        case "number", "percent":
            if !hasArguments { return .valid(.type, type: name) }
            let only = arguments.count == 1 ? arguments[0] : ""
            let raw = name == "number" && only.lowercased() == "raw"
            return raw || (arguments.count == 1 && isDigits(only)) ? .valid(.type, type: name) : .invalid
        case "money":
            guard hasArguments, (1...2).contains(arguments.count), matches(#"^([a-z]{3})$"#, arguments[0]) != nil
            else { return .invalid }
            return arguments.count == 1 || isDigits(arguments[1]) ? .valid(.type, type: name) : .invalid
        case "width", "sort":
            return .invalid
        default:
            return .unknown
        }
    }

    /// The items of a directive line with what is wrong with each.
    public static func analyze(_ line: String) -> [TableDirectiveItem] {
        let parts = items(of: line)
        let readings = parts.map { read($0.text) }
        // The type of the column is its first valid type: a summary is judged against it.
        let columnType = readings.lazy.compactMap { reading -> String? in
            if case .valid(.type, let type) = reading { return type }
            return nil
        }.first
        var seen = Set<Kind>()
        return zip(parts, readings).map { part, reading in
            var problem: TableDirectiveProblem?
            switch reading {
            case .unknown: problem = .unknown
            case .invalid: problem = .invalidArgument
            case .valid(let kind, _):
                if !seen.insert(kind).inserted {
                    problem = .duplicate
                } else if kind == .summary, !summaryUsable(part.text.lowercased(), type: columnType) {
                    problem = .unusable
                }
            }
            return TableDirectiveItem(range: part.range, problem: problem)
        }
    }

    /// What the valid items of `line` already say: the type of the column and the kinds that are used up.
    static func usage(of line: String) -> (type: String?, kinds: Set<Kind>) {
        var type: String?
        var kinds = Set<Kind>()
        for part in items(of: line) {
            if case .valid(let kind, let name) = read(part.text) {
                kinds.insert(kind)
                if kind == .type, type == nil { type = name }
            }
        }
        return (type, kinds)
    }

    /// Whether the summary `function` means something for a column of `type` (`nil` is text); `count` always does.
    public static func summaryUsable(_ function: String, type: String?) -> Bool {
        if function == "count" { return true }
        guard let type else { return false }
        let numeric = type == "number" || type == "money" || type == "percent"
        if function == "sum" || function == "avg" { return numeric }
        return numeric || type == "date"
    }
}

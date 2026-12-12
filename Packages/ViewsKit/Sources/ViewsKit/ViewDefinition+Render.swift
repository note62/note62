import Foundation

extension ViewDefinition {
    /// The definition as the body of a `view` block. Parsing the result gives the same definition.
    public var blockText: String {
        var lines = ["type: \(layout.typeName)"]
        var source: [String] = []
        if let folder = self.source.folder { source.append("folder:\(folder)") }
        // The parser drops one `#` of a tag, so a tag that starts with one gets a second.
        source += self.source.tags.map { "tag:" + ($0.hasPrefix("#") ? "#" : "") + $0 }
        if !source.isEmpty { lines.append("source: " + source.map(Self.item).joined(separator: ", ")) }
        if !self.source.includesSubfolders { lines.append("subfolders: no") }
        if !filters.isEmpty { lines.append("filter: " + filters.map(Self.render).joined(separator: " and ")) }
        if !sort.isEmpty { lines.append("sort: " + sort.map(Self.render).joined(separator: ", ")) }
        if let limit { lines.append("limit: \(limit)") }
        switch layout {
        case .table(let table):
            if !table.columns.isEmpty {
                let columns = table.columns.map { column in
                    Self.item(column.name, extraSpecials: [":"]) + (column.type.map { ":" + $0.rawValue } ?? "")
                }
                lines.append("columns: [" + columns.joined(separator: ", ") + "]")
            }
            if let group = table.group { lines.append("group: " + Self.render(group)) }
            if !table.totals.isEmpty {
                lines.append(
                    "totals: "
                        + table.totals.map { Self.name($0.column) + " " + $0.operation.rawValue }
                        .joined(separator: ", "))
            }
        case .kanban(let kanban):
            lines.append("items: \(kanban.items.rawValue)")
            switch kanban.by {
            case .property(let name): lines.append("by: " + Self.item(name))
            case .state: lines.append("by: state")
            case .tag: lines.append("by: tag")
            }
            if !kanban.lanes.isEmpty {
                lines.append("lanes: [" + kanban.lanes.map(Self.item).joined(separator: ", ") + "]")
            }
            if let wip = kanban.wip { lines.append("wip: \(wip)") }
        case .calendar(let calendar):
            if let folder = calendar.dailyFolder { lines.append("daily: " + Self.item(folder)) }
        }
        return lines.joined(separator: "\n")
    }

    /// The definition as a complete block with its fences, ready to be put into a note.
    public var fencedBlock: String { "```view\n" + blockText + "\n```" }

    /// An item of a list, in quotes when it would otherwise be read differently.
    /// The name of a column or property where it is followed by something (`sort`, `group`, `totals`, `filter`): it
    /// is quoted also when it has spaces or operator characters.
    private static func name(_ text: String) -> String {
        item(text, extraSpecials: ["=", "!", "<", ">"] + text.filter(\.isWhitespace))
    }

    private static func item(_ text: String) -> String { item(text, extraSpecials: []) }

    private static func item(_ text: String, extraSpecials: [Character]) -> String {
        let needsQuotes =
            text.isEmpty || text.first == "\"" || text.first == "'" || text.first == "["
            || text.first?.isWhitespace == true
            || text.last?.isWhitespace == true || text.contains(",") || text.contains("]")
            || text.contains("\"") || text.contains("'") || text.first == "#"
            || extraSpecials.contains(where: text.contains)
        return needsQuotes ? quote(text) : text
    }

    private static func quote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func render(_ sort: ViewSort) -> String {
        name(sort.column) + (sort.direction == .descending ? " desc" : "")
    }

    /// A condition as text. It is written plainly when that reads back as the same condition, also between two
    /// others (`and` in a value must not split it), else with the name and the value in quotes.
    private static func render(_ filter: ViewFilter) -> String {
        let plain = text(of: filter, quoting: false)
        return reads(plain, as: filter) ? plain : text(of: filter, quoting: true)
    }

    private static func reads(_ text: String, as filter: ViewFilter) -> Bool {
        let other = ViewFilter(field: "zz", condition: .equals("1"))
        let probes: [(String, [ViewFilter])] = [
            (text, [filter]), (text + " and zz = 1", [filter, other]), ("zz = 1 and " + text, [other, filter]),
        ]
        return probes.allSatisfy { probe, expected in
            (try? DefinitionReader.parseFilters(Array(probe.unicodeScalars), column: 1)) == expected
        }
    }

    private static func text(of filter: ViewFilter, quoting: Bool) -> String {
        func operand(_ text: String) -> String {
            let needsQuotes =
                quoting || text.isEmpty || text.first?.isWhitespace == true || text.last?.isWhitespace == true
                || text.contains("\"") || text.contains("'")
            return needsQuotes ? quote(text) : text
        }
        let field = quoting ? quote(filter.field) : name(filter.field)
        switch filter.condition {
        case .equals(let value): return "\(field) = \(operand(value))"
        case .notEquals(let value): return "\(field) != \(operand(value))"
        case .less(let value): return "\(field) < \(operand(value))"
        case .lessOrEqual(let value): return "\(field) <= \(operand(value))"
        case .greater(let value): return "\(field) > \(operand(value))"
        case .greaterOrEqual(let value): return "\(field) >= \(operand(value))"
        case .contains(let value): return "\(field) contains \(operand(value))"
        case .isEmpty: return "\(field) is empty"
        case .isNotEmpty: return "\(field) is not empty"
        case .withinLastDays(let days): return "\(field) in last \(days) days"
        }
    }
}

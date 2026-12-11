import Foundation

public struct TableColumnInfo: Sendable, Hashable {
    public var name: String
    /// The type set in the definition, or the one inferred from the values (text for a column without any).
    public var type: ViewValueType
}

public struct TableRow: Sendable, Hashable {
    public var noteID: UUID
    public var path: String
    public var title: String
    /// One value per column of ``TableResult/columns``.
    public var cells: [ViewValue]
}

/// The value of a total; ``ViewValue/empty`` when the column has nothing to total (`avg` of no numbers).
public struct TableTotal: Sendable, Hashable {
    public var total: ViewTotal
    public var value: ViewValue
}

public struct TableGroup: Sendable, Hashable {
    /// The value rows share, ``ViewValue/empty`` for the group of rows without one (and for a table without
    /// grouping, which has the one group).
    public var key: ViewValue
    public var rows: [TableRow]
    public var totals: [TableTotal]
}

public struct TableResult: Sendable, Hashable {
    public var columns: [TableColumnInfo]
    /// The column the groups are made by, nil for a table without grouping (one group).
    public var groupColumn: String?
    public var groups: [TableGroup]
    /// Totals over all rows.
    public var totals: [TableTotal]
    public var rowCount: Int

    public var rows: [TableRow] { groups.flatMap(\.rows) }
}

extension ViewDefinition {
    /// Evaluates a table over notes (docs/18). A pure function: nothing but the arguments is read. Order of the
    /// steps: filter, sort (stable, empty values last), limit, group, totals. Groups are in the order of the
    /// group column (the group without a value last).
    public func evaluateTable(_ notes: [ViewNote], context: ViewContext) -> TableResult {
        guard case .table(let layout) = layout else {
            return TableResult(columns: [], groupColumn: nil, groups: [], totals: [], rowCount: 0)
        }
        let specs = layout.columns.isEmpty ? TableLayout.defaultColumns : layout.columns
        var selected = notes.filter { note in
            filters.allMatch(context: context) { note.value(of: $0, context: context) }
        }
        selected = ViewOrdering.sorted(selected, by: sort) { $0.value(of: $1, context: context) }
        if let limit { selected = Array(selected.prefix(max(limit, 0))) }

        let values = selected.map { note in specs.map { note.value(of: $0.name, context: context) } }
        let columns = specs.enumerated().map { position, spec in
            TableColumnInfo(name: spec.name, type: spec.type ?? Self.inferType(values.map { $0[position] }))
        }
        func row(_ position: Int) -> TableRow {
            let note = selected[position]
            return TableRow(noteID: note.id, path: note.path, title: note.title, cells: values[position])
        }

        var groups: [TableGroup] = []
        if let group = layout.group {
            var buckets: [(key: ViewValue, positions: [Int])] = []
            for position in selected.indices {
                let key = Self.groupKey(selected[position].value(of: group.column, context: context))
                if let found = buckets.firstIndex(where: { Self.sameGroup($0.key, key) }) {
                    buckets[found].positions.append(position)
                } else {
                    buckets.append((key, [position]))
                }
            }
            let groupOrder = [ViewSort(column: "key", direction: group.direction)]
            buckets = ViewOrdering.sorted(buckets, by: groupOrder) { bucket, _ in bucket.key }
            groups = buckets.map { bucket in
                TableGroup(
                    key: bucket.key, rows: bucket.positions.map(row),
                    totals: Self.totals(layout.totals, columns: specs, values: bucket.positions.map { values[$0] }))
            }
        } else {
            let all = Array(selected.indices)
            groups = [
                TableGroup(
                    key: .empty, rows: all.map(row), totals: Self.totals(layout.totals, columns: specs, values: values))
            ]
        }
        return TableResult(
            columns: columns, groupColumn: layout.group?.column, groups: groups,
            totals: Self.totals(layout.totals, columns: specs, values: values), rowCount: selected.count)
    }

    /// The type of a column from its values: the one type of all non-empty values, text when they differ (a number
    /// among texts), text for a column without values. Lists are lists, whatever they hold.
    static func inferType(_ values: [ViewValue]) -> ViewValueType {
        var found: ViewValueType?
        for value in values {
            guard !value.isEmpty, let type = value.type else { continue }
            if let known = found, known != type { return .text }
            found = type
        }
        return found ?? .text
    }

    /// Rows with a list value are grouped by the list as text; a value that is empty has no group.
    private static func groupKey(_ value: ViewValue) -> ViewValue {
        if value.isEmpty { return .empty }
        if case .list(let items) = value {
            return .text(items.filter { !$0.isEmpty }.map(\.displayText).joined(separator: ", "))
        }
        return value
    }

    private static func sameGroup(_ lhs: ViewValue, _ rhs: ViewValue) -> Bool {
        if lhs.isEmpty || rhs.isEmpty { return lhs.isEmpty && rhs.isEmpty }
        if case .text(let a) = lhs, case .text(let b) = rhs {
            return a.precomposedStringWithCanonicalMapping.lowercased()
                == b.precomposedStringWithCanonicalMapping.lowercased()
        }
        return lhs == rhs
    }

    private static func totals(_ totals: [ViewTotal], columns: [ViewColumn], values: [[ViewValue]]) -> [TableTotal] {
        totals.map { total in
            guard let position = columns.firstIndex(where: { $0.name == total.column }) else {
                return TableTotal(total: total, value: .empty)
            }
            let cells = values.map { $0[position] }
            switch total.operation {
            case .count:
                return TableTotal(total: total, value: .number(Double(cells.filter { !$0.isEmpty }.count)))
            case .sum, .average:
                let numbers = cells.compactMap { cell -> Double? in
                    if case .number(let number) = cell { return number }
                    return nil
                }
                guard !numbers.isEmpty else { return TableTotal(total: total, value: .empty) }
                let sum = numbers.reduce(0, +)
                return TableTotal(
                    total: total, value: .number(total.operation == .sum ? sum : sum / Double(numbers.count)))
            }
        }
    }
}
